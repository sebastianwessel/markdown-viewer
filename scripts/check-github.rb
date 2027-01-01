# Use the system YAML parser. Never deserialize tagged objects or follow aliases.
require 'yaml'

def require_artifact(job, expected_id)
  downloads = job.fetch('steps').select { |step| step['uses'].to_s.start_with?('actions/download-artifact@') }
  unless downloads.size == 1 && downloads.first.dig('with', 'artifact-ids') == expected_id
    raise "Expected exactly one download by artifact ID #{expected_id}"
  end
end

def validate_release(config)
  # Psych can read the unquoted YAML key "on" as true.
  triggers = config['on'] || config[true]
  raise 'Release must be manual' unless triggers.keys == ['workflow_dispatch']
  inputs = triggers.dig('workflow_dispatch', 'inputs')
  mode = inputs.fetch('mode')
  distribution = inputs.fetch('distribution')
  unsigned = 'Unsigned — Apple has not verified this app'
  signed = 'Signed — requires Apple Developer ID'
  unless distribution['default'] == unsigned && distribution['options'] == [unsigned, signed]
    raise 'Choose Unsigned by default or explicitly request Developer ID signing'
  end
  unless inputs.keys.sort == %w[distribution mode version] && mode['default'] == 'Test release' &&
         mode['options'] == ['Test release', 'Publish release']
    raise 'Require an explicit choice to publish. Default to a test.'
  end
  jobs = config.fetch('jobs')
  signing_environment = "${{ needs.resolve.outputs.signing == 'Signed' && 'release-signing' || 'release-unsigned' }}"
  unless jobs.dig('resolve', 'outputs', 'signing') == '${{ steps.version.outputs.signing }}' &&
         jobs.dig('resolve', 'steps', 0, 'env', 'DISTRIBUTION') == '${{ inputs.distribution }}' &&
         jobs.dig('resolve', 'steps', 0, 'env', 'MODE') == '${{ inputs.mode }}' &&
         jobs.dig('signing-preflight', 'environment') == signing_environment &&
         jobs.dig('signing-preflight', 'needs') == 'resolve' &&
         jobs.dig('verify', 'needs') == %w[resolve signing-preflight] &&
         jobs.dig('verify', 'uses') == './.github/workflows/verify.yml' &&
         jobs.dig('package', 'environment') == signing_environment &&
         jobs.dig('package', 'needs') == %w[resolve verify] &&
         %w[package homebrew install].all? { |job| jobs.dig(job, 'env', 'MD_RELEASE_SIGNING') == '${{ needs.resolve.outputs.signing }}' } &&
         jobs.dig('publish', 'steps', -1, 'env', 'MD_RELEASE_SIGNING') == '${{ needs.resolve.outputs.signing }}' &&
         jobs.dig('publish', 'needs') == %w[resolve package] &&
         jobs.dig('publish', 'environment') == 'release-publish' &&
         jobs.dig('publish', 'if') == "inputs.mode == 'Publish release'" &&
         jobs.dig('homebrew', 'needs') == %w[resolve package publish] &&
         jobs.dig('homebrew', 'environment') == 'homebrew' &&
         jobs.dig('homebrew', 'if') == "inputs.mode == 'Publish release' && github.repository == 'sebastianwessel/markdown-viewer'"
    raise 'Require verified signing, explicit publication and the protected tap in that order'
  end
  signed_only = "needs.resolve.outputs.signing == 'Signed'"
  conditions = {
    ['signing-preflight', 'warning'] => "needs.resolve.outputs.signing == 'AdHoc'",
    ['signing-preflight', 'credentials'] => signed_only,
    ['package', 'sign'] => signed_only,
    ['package', 'retest'] => signed_only,
    ['homebrew', 'push'] => "steps.cask.outputs.changed == 'true'"
  }
  jobs.each do |name, job|
    raise "Never ignore failure in #{name}" if job['continue-on-error']
    if name != 'publish' && job.fetch('permissions', {}).value?('write')
      raise "Unexpected release write permission for #{name}"
    end
    job.fetch('steps', []).each do |step|
      condition = conditions.delete([name, step['id']])
      if step.to_s.include?('secrets.') && name != 'homebrew' && condition != signed_only
        raise "Signing secrets cannot be used for an unsigned release in #{name}"
      end
      if step['if'] != condition || step['continue-on-error']
        raise "Never skip or ignore a required release step in #{name}"
      end
    end
  end
  raise "Missing conditional steps: #{conditions.keys}" unless conditions.empty?
  package = jobs.fetch('package')
  steps = package.fetch('steps')
  require_artifact(package, "${{ needs.verify.outputs.unsigned-artifact-id || 'missing' }}")
  unless package.dig('outputs', 'artifact-id') == '${{ steps.bundle.outputs.artifact-id }}' &&
         package.dig('outputs', 'receipt') == '${{ steps.receipt.outputs.sha256 }}' &&
         steps.any? { |step| step['id'] == 'bundle' && step.dig('with', 'path').include?('build/candidate.json') }
    raise 'Pass the verified archive and release candidate by artifact ID with its receipt'
  end
  # The release fixtures exercise the scripts. Check the sequence and wiring here.
  required = [
    'test "$(cat build/verified-commit.txt)" = "$GITHUB_SHA"',
    'test "$(cat unsigned-sha256.txt)" = "$(shasum -a 256 MarkdownViewer-macOS-arm64.zip)"',
    './scripts/prepare-release.sh --check-input', './scripts/sign-release.sh',
    './scripts/prepare-release.sh', 'ReleaseDownloadTests', './scripts/check-homebrew-upgrade.sh',
    'notarization-id.txt', 'actions/upload-artifact@'
  ]
  commands = steps.map { |step| step['run'] || step['uses'] }.join("\n")
  required.each do |command|
    _, match, commands = commands.partition(command)
    raise "Missing or out-of-order package check: #{command}" if match.empty?
  end
  %w[publish homebrew install].each do |name|
    require_artifact(jobs.fetch(name), "${{ needs.package.outputs.artifact-id || 'missing' }}")
  end
  unless jobs.dig('publish', 'steps', -1, 'env', 'EXPECTED_RECEIPT') == '${{ needs.package.outputs.receipt }}'
    raise 'Check the candidate receipt before creating a tag'
  end
  install = jobs.fetch('install')
  unless install['needs'] == %w[resolve package homebrew] && install['if'] == "inputs.mode == 'Publish release'" &&
         install['environment'].nil? && !install.to_s.include?('secrets.') &&
         install.dig('steps', -1, 'run').include?('brew install --cask sebastianwessel/tap/markdown-viewer') &&
         install.dig('steps', -1, 'run').include?('./scripts/check-bundle.py "$app" "$MD_RELEASE_SIGNING"')
    raise 'Check the public Homebrew install after publication without signing or tap credentials'
  end
end

def validate_workflow(path, config)
  raise "#{path}: set read-only workflow permissions" unless config['permissions'] == { 'contents' => 'read' }
  validate_release(config) if path == '.github/workflows/release.yml'
  if path == '.github/workflows/verify.yml'
    jobs = config.fetch('jobs')
    verify = jobs.fetch('verify')
    steps = verify.fetch('steps')
    cache_steps = steps.select { |step| step['uses'].to_s.start_with?('actions/cache@') }
    unless cache_steps.size == 1 &&
           cache_steps[0]['if'] == "github.event_name == 'push' || github.event_name == 'pull_request'" &&
           cache_steps[0].dig('with', 'restore-keys').nil? &&
           steps.any? { |step| step['name'] == 'Clear restored coverage data' && step['if'] == cache_steps[0]['if'] }
      raise 'Use exact-match caches only for PR and push verification, and clear coverage after restore'
    end
    unless (config['on'] || config[true]).dig('workflow_call', 'outputs', 'unsigned-artifact-id', 'value') ==
             '${{ jobs.verify.outputs.unsigned-artifact-id }}' &&
           jobs.dig('verify', 'outputs', 'unsigned-artifact-id') == '${{ steps.unsigned.outputs.artifact-id }}' &&
           jobs.dig('verify', 'env', 'APP_BUILD_NUMBER') == '${{ github.run_number }}'
      raise 'Preserve the verified archive identity and release build number'
    end
    unless jobs.keys == ['verify'] && verify['name'] == 'Build and test' &&
           !verify['if'] && !verify['continue-on-error'] && !verify['environment'] &&
           !verify.to_s.include?('secrets.') &&
           steps.none? { |step| step['continue-on-error'] } &&
           steps.any? { |step| !step['if'] && step['run'].to_s.include?('./scripts/test-bundle.py') } &&
           steps.any? { |step| !step['if'] && step['run'].to_s.include?('xcrun swift test --force-resolved-versions') }
      raise 'Require one unconditional Build and test status without deployment credentials'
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
