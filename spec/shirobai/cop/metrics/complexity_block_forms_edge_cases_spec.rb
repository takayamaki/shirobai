# frozen_string_literal: true

require "spec_helper"

# Edge-case regression guard: which block forms count as a decision point,
# and when a repeated `&.` on a block parameter is discounted.
#
# Stock's `CyclomaticComplexity::COUNTED_NODES` (shared by PerceivedComplexity)
# lists `block` but neither `numblock` nor `itblock`.
# So an iterating block with numbered parameters (`x.map { _1 }`) never counts.
# An `it` block depends on the target Ruby version:
# below 3.4 the parser has no `itblock`, so `x.map { it }` is a plain `block`
# (counted) and `it` is a method call;
# from 3.4 on it is an `itblock` (not counted) and `it` is a local variable,
# so a repeated `it&.foo` is discounted like any other local.
#
# prism always parses with its latest grammar, so the Rust side cannot tell
# these apart by itself: the wrapper passes "target below 3.4" as a flag.
#
# The sources are parsed at the target version under test (the shared
# `EdgeCaseParity#lint_offenses` always parses at the default version,
# which never produces an `itblock`).
RSpec.describe "Metrics complexity block forms" do
  def complexity_config(cop_name, target)
    base = RuboCop::ConfigLoader.default_configuration
    RuboCop::Config.new(
      {
        "AllCops" => base["AllCops"].merge("TargetRubyVersion" => target),
        cop_name => base[cop_name].merge("Enabled" => true, "Max" => 0)
      },
      "#{Dir.pwd}/.rubocop.yml"
    )
  end

  def offenses_at_target(klass, source, config)
    cop = klass.new(config)
    processed = RuboCop::ProcessedSource.new(source, config.target_ruby_version)
    processed.config = config
    processed.registry = RuboCop::Cop::Registry.global
    report = RuboCop::Cop::Commissioner.new([cop]).investigate(processed)
    expect(report.errors).to be_empty
    report.offenses.map { |o| [o.location.begin_pos, o.location.end_pos, o.message] }.sort
  end

  def expect_parity(stock_klass, shirobai_klass, source, config)
    stock = offenses_at_target(stock_klass, source, config)
    expect(stock).not_to be_empty, "fixture produced no stock offense; fix the source"
    expect(offenses_at_target(shirobai_klass, source, config)).to eq(stock)
  end

  {
    "Metrics/CyclomaticComplexity" => [
      RuboCop::Cop::Metrics::CyclomaticComplexity,
      Shirobai::Cop::Metrics::CyclomaticComplexity
    ],
    "Metrics/PerceivedComplexity" => [
      RuboCop::Cop::Metrics::PerceivedComplexity,
      Shirobai::Cop::Metrics::PerceivedComplexity
    ]
  }.each do |cop_name, klasses|
    [3.3, 3.4].each do |target|
      describe "#{cop_name} at TargetRubyVersion #{target}" do
        let(:config) { complexity_config(cop_name, target) }

        it "counts an iterating block with a named parameter" do
          expect_parity(*klasses, "def m(x)\n  x.map { |v| v + 1 }\nend\n", config)
        end

        it "does not count an iterating block with numbered parameters" do
          expect_parity(*klasses, "def m(x)\n  x.map { _1 + 1 }\nend\n", config)
        end

        it "counts an iterating `it` block only below 3.4" do
          expect_parity(*klasses, "def m(x)\n  x.map { it + 1 }\nend\n", config)
        end

        it "handles nested `it` blocks" do
          expect_parity(*klasses, "def m(x)\n  x.map { it.select { it > 1 } }\nend\n", config)
        end

        it "does not count a non-iterating `it` block" do
          expect_parity(*klasses, "def m(x)\n  x.tap { it + 1 }\n  -> { it }\nend\n", config)
        end

        it "discounts a repeated `&.` on `it` only from 3.4 on" do
          expect_parity(*klasses, "def m(x)\n  x.each { it&.a; it&.b }\nend\n", config)
        end

        it "discounts a repeated `&.` on `_1`" do
          expect_parity(*klasses, "def m(x)\n  x.each { _1&.a; _1&.b }\nend\n", config)
        end

        it "scores a `define_method` with an `it` block" do
          expect_parity(*klasses, "define_method(:m) do\n  it&.a\n  it&.b\n  [1].map { it }\nend\n", config)
        end
      end
    end
  end
end
