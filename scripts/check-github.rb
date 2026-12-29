# Use the system YAML parser. Never deserialize tagged objects or follow aliases.
require 'yaml'

def validate_release(config)
  # Psych can read the unquoted YAML key "on" as true.
  triggers = config['on'] || config[true]
  raise 'Release must be manual' unless triggers.keys == ['workflow_dispatch']
  mode = triggers.dig('workflow_dispatch', 'inputs', 'mode')
  distribution = triggers.dig('workflow_dispatch', 'inputs', 'distribution')
  signed = 'Signed — requires Apple Developer ID'
  unsigned = 'Unsigned — Apple has not verified this app'
  unless distribution['default'] == signed && distribution['options'] == [signed, unsigned]
    raise 'Require an explicit supported distribution mode'
  end
  unless mode['default'] == 'Test release' && mode['options'] == ['Test release', 'Publish release']
    raise 'Release must default to a test without publication'
  end
  jobs = config.fetch('jobs')
  unless jobs.dig('resolve', 'outputs', 'signing') == '${{ steps.version.outputs.signing }}' &&
         jobs.dig('resolve', 'steps', 0, 'env', 'DISTRIBUTION') == '${{ inputs.distribution }}' &&
         jobs.dig('resolve', 'steps', 0, 'env', 'MODE') == '${{ inputs.mode }}'
    raise 'Validate both release choices before requesting signing credentials'
  end
  steps = jobs.fetch('package').fetch('steps')
  download = steps.find { |step| step['name'] == 'Download the verified app from this run' }
  identity = steps.find { |step| step['name'] == 'Verify the build identity and archive before signing' }
  signing = steps.index { |step| step['run'] == './scripts/sign-release.sh' }
  adhoc = steps.index { |step| step['name'] == 'Verify the local signature for an unsigned release' }
  signed_tests = steps.find { |step| step['name'] == 'Test the signed release archive' }
  unchanged = steps.find { |step| step['name'] == 'Confirm the unsigned archive is the verified archive' }
  unless signed_tests&.dig('if') == "needs.resolve.outputs.signing == 'Signed'" &&
         signed_tests.fetch('run').include?('ReleaseDownloadTests') &&
         unchanged&.dig('if') == "needs.resolve.outputs.signing == 'AdHoc'" &&
         unchanged.fetch('run').include?('test "$(cat unsigned-sha256.txt)" = "$(shasum -a 256 MarkdownViewer-macOS-arm64.zip)"') &&
         steps.index(unchanged) > steps.index { |step| step['name'] == 'Prepare the release and tap from the final archive' }
    raise 'Retest signed archives and preserve the tested unsigned archive'
  end
  unless download&.dig('with', 'artifact-ids') == '${{ needs.verify.outputs.unsigned-artifact-id }}' &&
         identity && signing && adhoc && steps.index(download) < steps.index(identity) &&
         steps.index(identity) < signing && steps.index(identity) < adhoc &&
         steps[signing]['if'] == "needs.resolve.outputs.signing == 'Signed'" &&
         steps[adhoc]['if'] == "needs.resolve.outputs.signing == 'AdHoc'" &&
         steps[adhoc]['run'].include?("grep -Fx 'Signature=adhoc'") &&
         identity.fetch('run').include?('test "$(cat build/verified-commit.txt)" = "$GITHUB_SHA"') &&
         identity.fetch('run').include?('test "$(cat unsigned-sha256.txt)" = "$(shasum -a 256 MarkdownViewer-macOS-arm64.zip)"') &&
         identity.fetch('run').include?('./scripts/prepare-release.sh --check-input')
    raise 'Verify the archive identity and apply the chosen signing checks'
  end
  final = steps.index { |step| step['run'].to_s.lines.map(&:strip).include?('./scripts/prepare-release.sh') }
  upgrade = steps.index { |step| step['run'] == './scripts/check-homebrew-upgrade.sh build/current.rb' }
  upload = steps.index { |step| step['id'] == 'bundle' }
  unless final && upgrade && upload && signing < final && adhoc < final && final < upgrade && upgrade < upload &&
         !steps[final]['if'] && !steps[final]['continue-on-error'] &&
         !steps[signing]['continue-on-error'] && !steps[adhoc]['continue-on-error'] &&
         !steps[upgrade]['continue-on-error'] && !steps[upgrade]['if']
    raise 'Require the Homebrew installation and upgrade checks before saving release artifacts'
  end
  unless jobs.dig('signing-preflight', 'steps', 0, 'if') == "needs.resolve.outputs.signing == 'Signed'" &&
         jobs.dig('package', 'env', 'MD_RELEASE_SIGNING') == '${{ needs.resolve.outputs.signing }}' &&
         jobs.dig('homebrew', 'env', 'MD_RELEASE_SIGNING') == '${{ needs.resolve.outputs.signing }}' &&
         jobs.dig('signing-preflight', 'environment') == 'release-signing' &&
         jobs.dig('signing-preflight', 'needs') == 'resolve' &&
         jobs.dig('verify', 'needs') == %w[resolve signing-preflight] &&
         jobs.dig('package', 'environment') == 'release-signing' &&
         jobs.dig('package', 'needs') == %w[resolve verify] &&
         jobs.dig('publish', 'needs') == %w[resolve package] &&
         jobs.dig('publish', 'if') == "inputs.mode == 'Publish release'" &&
         jobs.dig('homebrew', 'needs') == %w[resolve package publish] &&
         jobs.dig('homebrew', 'environment') == 'homebrew' &&
         jobs.dig('homebrew', 'if') == "inputs.mode == 'Publish release' && github.repository == 'sebastianwessel/markdown-viewer'"
    raise 'Require verified signing, explicit publication and the protected tap in that order'
  end
  install = jobs.fetch('install')
  unless install['needs'] == %w[package homebrew] && install['if'] == "inputs.mode == 'Publish release'" &&
         install['environment'].nil? && install.dig('steps', 0, 'with', 'artifact-ids') == '${{ needs.package.outputs.artifact-id }}' &&
         install.dig('steps', 1, 'run').include?('brew install --cask sebastianwessel/tap/markdown-viewer') &&
         !install.to_s.include?('secrets.')
    raise 'Check the public Homebrew install after publication without signing or tap credentials'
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
