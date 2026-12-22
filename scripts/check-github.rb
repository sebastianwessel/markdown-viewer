# Use the system YAML parser. Never deserialize tagged objects or follow aliases.
require 'yaml'

def validate_release(config)
  # Psych can read the unquoted YAML key "on" as true.
  triggers = config['on'] || config[true]
  raise 'Release must be manual' unless triggers.keys == ['workflow_dispatch']
  mode = triggers.dig('workflow_dispatch', 'inputs', 'mode')
  distribution = triggers.dig('workflow_dispatch', 'inputs', 'distribution')
  unless distribution['default'] == 'Signed' && distribution['options'] == %w[AdHoc Signed]
    raise 'Require an explicit supported distribution mode'
  end
  unless mode['default'] == 'Rehearse' && mode['options'] == %w[Rehearse Publish]
    raise 'Release must default to a non-publishing rehearsal'
  end
  jobs = config.fetch('jobs')
  steps = jobs.fetch('package').fetch('steps')
  download = steps.find { |step| step['name'] == 'Download the verified app from this run' }
  identity = steps.find { |step| step['name'] == 'Verify the build identity and archive before signing' }
  signing = steps.index { |step| step['run'] == './scripts/sign-release.sh' }
  adhoc = steps.index { |step| step['name'] == 'Verify ad-hoc signature' }
  unless download&.dig('with', 'artifact-ids') == '${{ needs.verify.outputs.unsigned-artifact-id }}' &&
         identity && signing && adhoc && steps.index(download) < steps.index(identity) &&
         steps.index(identity) < signing && steps.index(identity) < adhoc &&
         steps[signing]['if'] == "inputs.distribution == 'Signed'" &&
         steps[adhoc]['if'] == "inputs.distribution == 'AdHoc'" &&
         steps[adhoc]['run'].include?("grep -Fx 'Signature=adhoc'") &&
         identity.fetch('run').include?('test "$(cat build/verified-commit.txt)" = "$GITHUB_SHA"') &&
         identity.fetch('run').include?('test "$(cat unsigned-sha256.txt)" = "$(shasum -a 256 MarkdownViewer-macOS-arm64.zip)"') &&
         identity.fetch('run').include?('./scripts/prepare-release.sh')
    raise 'Verify the archive identity and apply the chosen signing checks'
  end
  upgrade = steps.index { |step| step['run'] == './scripts/check-homebrew-upgrade.sh build/current.rb' }
  upload = steps.index { |step| step['id'] == 'bundle' }
  unless upgrade && upload && upgrade < upload && signing < upload && adhoc < upload &&
         !steps[signing]['continue-on-error'] && !steps[adhoc]['continue-on-error'] &&
         !steps[upgrade]['continue-on-error'] && !steps[upgrade]['if']
    raise 'Require the Homebrew installation and upgrade checks before saving release artifacts'
  end
  unless jobs.dig('signing-preflight', 'steps', 0, 'if') == "inputs.distribution == 'Signed'" &&
         jobs.dig('package', 'env', 'MD_RELEASE_SIGNING') == '${{ inputs.distribution }}' &&
         jobs.dig('homebrew', 'env', 'MD_RELEASE_SIGNING') == '${{ inputs.distribution }}' &&
         jobs.dig('signing-preflight', 'environment') == 'release-signing' &&
         jobs.dig('signing-preflight', 'needs') == 'resolve' &&
         jobs.dig('verify', 'needs') == %w[resolve signing-preflight] &&
         jobs.dig('package', 'environment') == 'release-signing' &&
         jobs.dig('package', 'needs') == %w[resolve verify] &&
         jobs.dig('publish', 'needs') == %w[resolve package] &&
         jobs.dig('publish', 'if') == "inputs.mode == 'Publish'" &&
         jobs.dig('homebrew', 'needs') == %w[resolve package publish] &&
         jobs.dig('homebrew', 'environment') == 'homebrew' &&
         jobs.dig('homebrew', 'if') == "inputs.mode == 'Publish' && github.repository == 'sebastianwessel/markdown-viewer'"
    raise 'Require verified signing, explicit publication and the protected tap in that order'
  end
  jobs.each do |name, job|
    next if name == 'publish'
    raise "Unexpected release write permission for #{name}" if job.fetch('permissions', {}).value?('write')
  end
end

def validate_workflow(path, config)
  raise "#{path}: set read-only workflow permissions" unless config['permissions'] == { 'contents' => 'read' }
  validate_release(config) if path == '.github/workflows/release.yml'
  if path == '.github/workflows/verify.yml'
    jobs = config.fetch('jobs')
    cache_steps = jobs.fetch('direct').fetch('steps').select { |step| step['uses'].to_s.start_with?('actions/cache@') }
    unless cache_steps.size == 1 &&
           cache_steps[0]['if'] == "github.event_name == 'push' || github.event_name == 'pull_request'" &&
           cache_steps[0].dig('with', 'restore-keys').nil? &&
           jobs.fetch('direct').fetch('steps').any? { |step| step['name'] == 'Clear restored coverage data' && step['if'] == cache_steps[0]['if'] }
      raise 'Use exact-match caches only for PR and push verification, and clear coverage after restore'
    end
    unless config.dig(true, 'workflow_call', 'outputs', 'unsigned-artifact-id', 'value') ==
             '${{ jobs.direct.outputs.unsigned-artifact-id }}' &&
           jobs.dig('direct', 'outputs', 'unsigned-artifact-id') == '${{ steps.unsigned.outputs.artifact-id }}' &&
           jobs.dig('direct', 'env', 'APP_BUILD_NUMBER') == '${{ github.run_number }}'
      raise 'Preserve the verified archive identity and release build number'
    end
    gate = jobs.fetch('verify')
    unless gate['name'] == 'Build and test' && gate['if'] == 'always()' &&
           gate['needs'] == %w[direct store] &&
           gate.dig('steps', 0, 'env') == {
             'DIRECT_RESULT' => '${{ needs.direct.result }}',
             'STORE_RESULT' => '${{ needs.store.result }}',
             'STORE_ENABLED' => "${{ vars.VERIFY_APP_STORE == 'true' }}"
           } &&
           jobs.dig('store', 'if') == "vars.VERIFY_APP_STORE == 'true'" &&
           gate.dig('steps', 0, 'run').include?('test "$DIRECT_RESULT" = success') &&
           gate.dig('steps', 0, 'run').include?('test "$STORE_RESULT" = success') &&
           gate.dig('steps', 0, 'run').include?('test "$STORE_RESULT" = skipped')
      raise 'Require direct checks and the App Store checks when enabled'
    end
  end

  config.fetch('jobs').each do |name, job|
    steps = job.fetch('steps', [])
    actions = [job['uses']] + steps.map { |step| step['uses'] }
    actions.compact.each do |action|
      next if action.start_with?('./')
      unless action.match?(/\A[^@]+@[0-9a-f]{40}\z/)
        raise "#{path}: pin #{action} to the upstream release commit"
      end
    end

    steps.each do |step|
      next unless step['uses'].to_s.start_with?('actions/checkout@')
      unless step.dig('with', 'ref').nil?
        raise "#{path}: unexpected checkout revision in #{name}"
      end
      if step.dig('with', 'persist-credentials') != false
        raise "#{path}: disable checkout credential persistence in #{name}"
      end
      if job.fetch('permissions', {}).value?('write')
        raise "#{path}: separate #{name} publication permissions from source checkout"
      end
    end
  end
end

Dir['.github/**/*.{yml,yaml}'].sort.each do |path|
  source = File.read(path)
  stream = YAML.parse_stream(source)
  raise "#{path}: expected one YAML document" unless stream.children.size == 1
  stream.each do |node|
    next unless node.mapping?
    keys = node.children.each_slice(2).map { |key, _| key.value }
    raise "#{path}: duplicate key near line #{node.start_line + 1}" unless keys.uniq == keys
  end
  config = YAML.safe_load(source)
  raise "#{path}: expected a YAML mapping" unless config.is_a?(Hash)
  validate_workflow(path, config) if path.start_with?('.github/workflows/')
  next unless path.start_with?('.github/ISSUE_TEMPLATE/') && !path.end_with?('/config.yml')

  ids = config.fetch('body').map { |field| field['id'] }.compact
  raise "#{path}: duplicate field ID" unless ids.uniq == ids
  # The app opens this form with a minimal, user-reviewed diagnostic summary.
  if path.end_with?('/bug_report.yml') && !(%w[version macos context] - ids).empty?
    raise "#{path}: retain the fields used by Help → Report a Problem"
  end
end
puts 'GitHub YAML, action pins and issue form checks passed.'
