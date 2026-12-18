# Static contract for the three validation modes: Fast CI (PR), manual Full
# Regression, and the privileged TestFlight release workflow. No network or
# real release is involved.
require "yaml"

ROOT = File.expand_path("../..", __dir__)

def workflow(name)
  YAML.safe_load_file(File.join(ROOT, ".github/workflows", name))
end

def trigger(data)
  data["on"] || data[true] || {}
end

def assert(condition, message)
  raise message unless condition
end

def assert_equal(expected, actual, message)
  raise "#{message}: expected #{expected.inspect}, got #{actual.inspect}" unless expected == actual
end

def job_text(job)
  YAML.dump(job)
end

fast = workflow("fast-ci.yml")
fast_trigger = trigger(fast)
assert_equal(["pull_request"], fast_trigger.keys, "Fast CI must be a pull-request-only workflow")
assert_equal(["main"], fast_trigger["pull_request"]["branches"], "Fast CI targets main")
assert(!fast_trigger["pull_request"].key?("paths"), "Fast CI must not use path filters that leave checks pending")
assert(!fast.key?("push"), "Fast CI must not start after merge to main")
assert(fast["concurrency"]["cancel-in-progress"] == true, "Fast CI must cancel superseded PR runs")
assert(fast["concurrency"]["group"].include?("pull_request.number"), "Fast CI concurrency must be per PR")
assert(!File.read(File.join(ROOT, ".github/workflows/fast-ci.yml")).include?("secrets."),
       "Fast CI must not receive signing or publishing secrets")
assert_equal(%w[changes static build tests validated], fast["jobs"].keys, "Fast CI job graph changed unexpectedly")
fast_jobs = fast["jobs"]
%w[static build tests].each do |job|
  assert(fast_jobs[job]["if"].include?("docs_only"), "Fast CI #{job} must be skipped for documentation-only PRs")
end
assert_equal(%w[core timers], fast_jobs["tests"]["strategy"]["matrix"]["shard"],
             "Fast CI must use two fast test shards")
assert(fast_jobs["tests"]["strategy"]["fail-fast"] == false, "A fast shard failure must not hide the other shard")
assert(fast_jobs["build"]["needs"] == ["changes"], "Build runs once, before the shared test matrix")
assert(fast_jobs["tests"]["needs"].include?("build"), "Fast tests must reuse the single shared build")
assert(fast_jobs["validated"]["needs"].sort == %w[build changes static tests].sort,
       "Validated tree must depend on every mandatory Fast CI job")
validated_text = job_text(fast_jobs["validated"])
assert(validated_text.include?("validated-tree-${{ github.run_id }}-${{ github.run_attempt }}"),
       "Validated artifact must be named with run and attempt")
assert(validated_text.include?("Artifacts/validated-tree.txt"), "Validated artifact must contain validated-tree.txt")
assert(validated_text.include?("if-no-files-found: error"), "A missing validated tree must fail")
assert(!validated_text.include?("retention-days: 7"), "Validated tree should outlive short test logs")
assert(validated_text.include?("retention-days: 30"), "Validated tree retention should be bounded at 30 days")

required_jobs = File.read(File.join(ROOT, "Scripts/validated_tree.py"))[/REQUIRED_JOBS = \((.*?)\n\)/m, 1]
  .scan(/"([^"]+)"/).flatten
fast_job_names = fast_jobs.flat_map do |_id, job|
  name = job["name"] || _id
  name.include?("matrix.shard") ? %w[core timers].map { |shard| name.sub("${{ matrix.shard }}", shard) } : [name]
end
assert_equal(required_jobs.sort, fast_job_names.sort, "Release validator required jobs must match Fast CI job names")

full = workflow("full-regression.yml")
full_trigger = trigger(full)
assert_equal(["workflow_dispatch"], full_trigger.keys, "Full Regression must be manual only")
assert(full_trigger["workflow_dispatch"]["inputs"].key?("ref"), "Full Regression must accept a ref")
assert(!full.key?("schedule"), "Full Regression must not have a schedule")
assert(!File.read(File.join(ROOT, ".github/workflows/full-regression.yml")).include?("secrets."),
       "Full Regression must not receive signing or publishing secrets")
assert_equal("full-regression", full["concurrency"]["group"], "Full Regression must serialize identical full runs")
assert(full["concurrency"]["cancel-in-progress"] == false, "A full regression run must not be cancelled mid-flight")
full_jobs = full["jobs"]
assert_equal(%w[app-timers app-rest live-activity profile-photos],
             full_jobs["test"]["strategy"]["matrix"]["shard"], "Full Regression keeps four measured shards")
assert(full_jobs["source"]["steps"].any? { |s| s["with"].to_s.include?("inputs.ref || github.ref") },
       "Full Regression must check out the requested ref")
assert(full_jobs["checks"].to_s.include?("ci-checks.sh"), "Full Regression reuses shared checks")
assert(full_jobs["test"]["steps"].any? { |s| s.to_s.include?("full-regression-tests-") },
       "Full Regression must preserve xcresult and diagnostics")
assert(!File.read(File.join(ROOT, ".github/workflows/full-regression.yml")).include?("fastlane ios beta"),
       "Full Regression must not publish")
assert(!File.read(File.join(ROOT, ".github/workflows/full-regression.yml")).include?("ci-signing.sh"),
       "Full Regression must not use signing material")

release = workflow("testflight.yml")
release_trigger = trigger(release)
assert_equal(%w[push workflow_dispatch], release_trigger.keys.sort, "TestFlight must be tag/manual only")
assert(!release_trigger.key?("pull_request"), "TestFlight must not run automatic pull-request tests")
assert_equal(["v*"], release_trigger["push"]["tags"], "TestFlight is triggered by version tags")
assert(release_trigger["workflow_dispatch"]["inputs"].key?("release_tag"), "Manual release needs a tag input")
assert(release["concurrency"]["cancel-in-progress"] == false, "A live release must not be cancelled")
release_jobs = release["jobs"]
assert(release_jobs["validate"]["steps"].to_s.include?("Scripts/validated_tree.py check"),
       "Release validates Fast CI by Tree SHA before signing")
assert(release_jobs["validate"]["outputs"]["reuse"].include?("steps.validate.outputs.reuse"),
       "Release exposes the reuse decision")
assert(release_jobs["validate"]["steps"].any? { |s| s["with"].to_s.include?("fetch-depth") },
       "Release validation needs full history to compare Fast CI config with the PR base")
assert(release_jobs["build"]["needs"].include?("schema"),
       "Fallback build must wait for the CloudKit Production check")
assert(release_jobs["build"]["if"].include?("needs.validate.outputs.reuse != 'true'"),
       "Release must skip the test-product build for a validated tree")
assert(release_jobs["tests"]["if"].include?("needs.validate.outputs.reuse != 'true'"),
       "Release must skip tests for a validated tree")
assert_equal(%w[core timers], release_jobs["tests"]["strategy"]["matrix"]["shard"],
             "Release fallback runs the ordinary two-shard Fast CI scope")
assert_equal(%w[app-timers app-rest live-activity profile-photos],
             full_jobs["test"]["strategy"]["matrix"]["shard"], "Full Regression remains the full UI suite")
release_needs = release_jobs["release"]["needs"]
%w[source validate schema build tests].each do |job|
  assert(release_needs.include?(job), "Release must depend on #{job}")
end
release_if = release_jobs["release"]["if"]
assert(release_if.include?("needs.validate.outputs.reuse == 'true'"), "Validated tree may go straight to signing")
assert(release_if.include?("needs.build.result == 'success'") && release_if.include?("needs.tests.result == 'success'"),
       "Without validated tree, a failed fallback must block release")
assert(release_jobs["source"]["steps"].to_s.include?("Scripts/validated_tree.py"),
       "Release source must reject tags predating Fast CI/Tree SHA scripts")
assert(release_jobs["schema"].to_s.include?("Scripts/ci-checks.sh all"),
       "Release re-verifies the complete static/tooling suite before signing")
assert(release_jobs["schema"].to_s.include?("ci-lint-tools.sh"),
       "Release installs the pinned lint tools before running static checks")
assert(release_jobs["source"]["steps"].to_s.include?("Manual TestFlight dispatch must use --ref main"),
       "Manual dispatch off main must fail explicitly instead of an all-skipped green run")
assert(fast_jobs["changes"].to_s.include?("previous_filename"),
       "Fast CI classification must include renamed files' previous path")
assert(release_jobs["schema"].to_s.include?("verify-production"),
       "Release verifies CloudKit Production immediately before signing")
release_steps = release_jobs["release"]["steps"].to_s
assert(release_steps.include?("ci-signing.sh setup"), "Release installs signing material")
assert(release_steps.include?("ci-signing.sh cleanup"), "Release always removes signing material")
assert(release_steps.include?("fastlane ios beta"), "Release still uses the existing delivery lane")
assert(release_steps.include?("git rev-parse HEAD"), "Release verifies the exact signed commit")
assert(!release_jobs["validate"].to_s.include?("secrets."), "Validation job must not receive secrets")
assert(!release_jobs["build"].to_s.include?("secrets."), "Fallback build must not receive secrets")
assert(!release_jobs["tests"].to_s.include?("secrets."), "Fallback tests must not receive secrets")
assert(!File.read(File.join(ROOT, ".github/workflows/testflight.yml")).match?(/permissions:\s*\n\s*[^\n]*:\s*write/),
       "TestFlight must keep read-only default permissions")

cloudkit = workflow("cloudkit-schema.yml")
cloudkit_trigger = trigger(cloudkit)
assert(cloudkit_trigger.key?("workflow_dispatch") && cloudkit_trigger.key?("schedule"),
       "CloudKit schema workflow keeps management operations and weekly drift")
assert(!cloudkit_trigger.key?("pull_request") && !cloudkit_trigger.key?("push"),
       "Schema checks run in Fast CI, not in duplicate PR/main workflows")

puts "CI workflow contract checks passed"
