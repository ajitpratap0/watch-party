# Run from the repository root with ruby .github/scripts/check_ci.rb.
# Exercise the actual aggregate step against synthetic job results.
require 'json'
require 'open3'
require 'yaml'

workflow = YAML.safe_load(File.read('.github/workflows/ci.yml'))
jobs = workflow.fetch('jobs')
gate = jobs.fetch('ci-ok')
required = jobs.keys - ['ci-ok']
abort 'CI passed must depend on every job' unless gate.fetch('needs').sort == required.sort
abort 'CI passed must run after failures' unless gate.fetch('if') == 'always()'
step = gate.fetch('steps').fetch(0)
abort 'Expected the complete needs object' unless step.dig('env', 'RESULTS') == '${{ toJSON(needs) }}'
script = step.fetch('run')

def check(script, jobs, event, expected, label)
  env = { 'RESULTS' => JSON.generate(jobs), 'GITHUB_EVENT_NAME' => event, 'PATH' => ENV.fetch('PATH') }
  _, err, status = Open3.capture3(env, 'bash', '-eo', 'pipefail', '-c', script, unsetenv_others: true)
  abort "#{label} produced an unexpected result. #{err}" unless status.success? == expected
end

results = required.to_h { |job| [job, { 'result' => 'success' }] }
results['changes']['outputs'] = { 'ios' => 'false' }
skip_ios = results.merge('ios' => { 'result' => 'skipped' })
%w[push pull_request workflow_dispatch].each do |event|
  check(script, results, event, true, "all green on #{event}")
end
check(script, skip_ios, 'pull_request', true, 'intentional iOS skip')
%w[push workflow_dispatch].each do |event|
  check(script, skip_ios, event, false, "iOS skipped on #{event}")
end
['true', nil, ''].each do |flag|
  changes = { 'result' => 'success', 'outputs' => { 'ios' => flag }.compact }
  check(script, skip_ios.merge('changes' => changes), 'pull_request', false, "iOS filter #{flag.inspect}")
end
required.each do |job|
  check(script, results.reject { |key, _| key == job }, 'pull_request', false, "missing #{job}")
  %w[skipped cancelled failure unknown].each do |state|
    next if job == 'ios' && state == 'skipped'
    check(script, results.merge(job => { 'result' => state }), 'pull_request', false, "#{job} #{state}")
  end
end

# Keep routine builds separate from phone distribution.
android = jobs.fetch('android')
build = android.fetch('steps').find { |s| s['name'] == 'Build debug APK' }
commands = build.fetch('run').lines.map(&:strip)
unless commands.first == 'unset WP_TEST_KEYSTORE WP_TEST_KEYSTORE_PASSWORD' &&
       commands[1]&.start_with?('flutter build apk --debug')
  abort 'Clear both signing overrides immediately before the Android debug build'
end
abort 'Keep secrets out of public CI' if workflow.to_json.match?(/secrets\s*[.\[]|ANDROID_TEST_KEYSTORE/i)
uploads = jobs.flat_map do |job, config|
  config.fetch('steps').filter_map do |s|
    next unless s['uses'].to_s.start_with?('actions/upload-artifact@')
    [job, s.dig('with', 'name'), s.dig('with', 'path').lines.map(&:strip)]
  end
end
expected = [
  ['app', 'app-coverage', ['app/coverage/lcov.info']],
  ['e2e', 'e2e-logs', ['firebase.log', 'server/wrangler.log']]
]
abort 'Review changes to the public artifact list' unless uploads.sort == expected.sort
puts 'CI result scenarios and public build restrictions passed.'
