# frozen_string_literal: true

require "rubocop"
require "rubocop/rspec/support"

$LOAD_PATH.unshift File.join(__dir__, "..", "lib")
require "shirobai"

# Vendor spec support helpers used by the upstream cop specs we re-run verbatim
# (e.g. `trailing_whitespace`).
require_relative "../vendor/rubocop/spec/support/misc_helper"
# `strip_margin` is used by some upstream cop specs to build indented fixtures.
require_relative "../vendor/rubocop/spec/core_ext/string"
# Shared examples used by the EmptyLinesAround{Class,Module}Body specs.
require_relative "../vendor/rubocop/spec/support/empty_lines_around_body_shared_examples"
# Shared examples (`aligned` / `misaligned`) used by the EndAlignment spec.
require_relative "../vendor/rubocop/spec/support/alignment_examples"
# `:project_index`-tagged vendor examples: provides `build_index` and skips
# each example when the rubydex gem is unavailable.
require_relative "../vendor/rubocop/spec/support/project_index_metadata"
# Shared examples used by the MultilineMethodCallBraceLayout spec.
require_relative "../vendor/rubocop/spec/support/multiline_literal_brace_helper"
require_relative "../vendor/rubocop/spec/support/multiline_literal_brace_layout_examples"
require_relative "../vendor/rubocop/spec/support/multiline_literal_brace_layout_trailing_comma_examples"
# Differential helpers for the per-cop edge-case regression specs
# (`spec/shirobai/cop/<dept>/<name>_edge_cases_spec.rb`).
require_relative "support/edge_case_parity"
# Call-count helpers that pin which path a wrapper takes on CRLF files.
require_relative "support/standalone_path_parity"

RSpec.configure do |config|
  config.expect_with :rspec do |expectations|
    expectations.include_chain_clauses_in_custom_matcher_descriptions = true
  end

  config.mock_with :rspec do |mocks|
    mocks.verify_partial_doubles = true
  end

  config.shared_context_metadata_behavior = :apply_to_host_groups
  config.filter_run_when_matching :focus
  config.order = :defined

  # Upstream's exclusions, so `PARSER_ENGINE=prism bundle exec rspec` runs the
  # vendor specs the same way upstream's `rake prism_spec` does.
  # One filter per key, because RSpec keeps only the first one registered.
  broken_environments = [CopHelper.prism_engine? ? :prism : :parser]
  config.filter_run_excluding broken_on: ->(environment) { broken_environments.include?(environment) }
  config.filter_run_excluding unsupported_on: :prism if CopHelper.prism_engine?
end

module VendorSpecHelper
  VENDOR_SPEC_ROOT = File.expand_path("../vendor/rubocop/spec", __dir__)

  # `root` defaults to the rubocop submodule; plugin gem suites (e.g.
  # gems/shirobai-performance) pass their own vendor spec root.
  def self.load_vendor_spec(example_group, relative_path, pending: [], root: VENDOR_SPEC_ROOT)
    full_path = File.join(root, relative_path)
    source = File.read(full_path)

    first_line = source.index(/^RSpec\.describe\b/)
    raise "Could not find RSpec.describe in #{relative_path}" unless first_line

    header_end = source.index("\n", first_line) + 1
    body = source[header_end..].sub(/\nend\s*\z/, "\n")
    lineno = source[0...header_end].count("\n") + 1

    unless pending.empty?
      patterns = Array(pending)
      example_group.before do |example|
        desc = example.full_description
        if patterns.any? { |p| desc.match?(p) }
          skip("staged: not yet ported")
        end
      end
    end

    class_eval_without_leaky_locals(example_group, body, full_path, lineno)
  end

  # `class_eval` so any `def helper(...)` in the vendor spec body becomes an
  # instance method on the example group (callable from inside `it` blocks).
  # `instance_eval` defines them on the example group's singleton class,
  # which examples cannot reach (we hit this with
  # `vendor/rubocop/spec/rubocop/cop/lint/unreachable_code_spec.rb`'s
  # `def wrap(str)` helper).
  #
  # A separate method with mangled parameter names: `class_eval(string)`
  # exposes the caller's LOCAL variables to the evaluated code, and locals
  # shadow `let` methods inside the vendor examples. `load_vendor_spec`'s
  # own `source` / `body` locals used to shadow the same-named `let`s of
  # `if_unless_modifier_spec.rb`, feeding the whole spec file to
  # `expect_offense`.
  def self.class_eval_without_leaky_locals(__example_group, __body, __path, __lineno)
    __example_group.class_eval(__body, __path, __lineno)
  end
end
