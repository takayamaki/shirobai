# frozen_string_literal: true

require "spec_helper"

# Edge cases for `Style/HashTransformKeys` around the `hash_receiver?` and
# `Hash[...]` patterns.
#
# - 1.93 (rubocop#16448): `hash_receiver?` matches `any_block`, so a
#   `group_by` / `to_h` / `tally` / `transform_*` / `each_with_object({})`
#   block that uses `_1` or `it` is a hash receiver too.
# - Every `hash_receiver?` arm needs a `send`: a `&.` call (`csend`) is not a
#   hash receiver. The block arms take a send with no arguments
#   (`group_by(1) { }` is not one), while the plain arms take any arguments,
#   and a `&blk` block pass is one more argument in parser.
# - 1.93 (rubocop#16452): `Hash[...]` must be a bare `Hash` or `::Hash`, not
#   a namespaced `Foo::Hash`. For `::Hash[...]` stock removes only
#   `Hash[`'s length from the start, which leaves broken code; shirobai
#   copies that.
RSpec.describe Shirobai::Cop::Style::HashTransformKeys do
  include EdgeCaseParity

  klasses = [
    RuboCop::Cop::Style::HashTransformKeys,
    Shirobai::Cop::Style::HashTransformKeys
  ]

  let(:config) { RuboCop::ConfigLoader.default_configuration }

  it "flags block receivers that use numbered parameters" do
    src = <<~RUBY
      x.group_by { _1.type }.to_h {|k, v| [foo(k), v]}
      x.each_with_object({}) { _2[foo(_1)] = 1 }.to_h {|k, v| [foo(k), v]}
      x.tally { _1 }.each_with_object({}) {|(k, v), h| h[foo(k)] = v}
      Hash[x.group_by { _1 }.map {|k, v| [foo(k), v]}]
    RUBY
    expect_lint_parity(*klasses, src, config)
    expect_correction_edits_parity(*klasses, src, config)
    expect_autocorrect_parity(*klasses, src, config)
  end

  context "with Ruby 3.4 (`it` blocks)" do
    before { stub_const("RuboCop::TargetRuby::DEFAULT_VERSION", 3.4) }

    it "flags block receivers that use `it`" do
      src = <<~RUBY
        x.group_by { it.type }.to_h {|k, v| [foo(k), v]}
        x.each_with_object({}) { it }.to_h {|k, v| [foo(k), v]}
      RUBY
      expect_lint_parity(*klasses, src, config)
      expect_correction_edits_parity(*klasses, src, config)
      expect_autocorrect_parity(*klasses, src, config)
    end
  end

  it "does not take a safe navigation call or a block send with arguments as a hash receiver" do
    src = <<~RUBY
      x&.group_by { |e| e.type }.to_h {|k, v| [foo(k), v]}
      x&.to_h.map {|k, v| [foo(k), v]}.to_h
      x.group_by(1) { |e| e.type }.to_h {|k, v| [foo(k), v]}
      x&.each_with_object({}) { }.to_h {|k, v| [foo(k), v]}
      x.each_with_object({}, 1) { }.to_h {|k, v| [foo(k), v]}
      x.each_with_object({a: 1}) { }.to_h {|k, v| [foo(k), v]}
    RUBY
    expect_lint_parity(*klasses, src, config, expect_offenses: false)
  end

  it "takes plain sends with arguments or a block pass as a hash receiver" do
    src = <<~RUBY
      x.to_h(&b).map {|k, v| [foo(k), v]}.to_h
      x.merge(&b).each_with_object({}) {|(k, v), h| h[foo(k)] = v}
      x.tally(&b).to_h {|k, v| [foo(k), v]}
      to_h.map {|k, v| [foo(k), v]}.to_h
      group_by { 1 }.to_h {|k, v| [foo(k), v]}
      x.group_by() { 1 }.to_h {|k, v| [foo(k), v]}
    RUBY
    expect_lint_parity(*klasses, src, config)
    expect_correction_edits_parity(*klasses, src, config)
    expect_autocorrect_parity(*klasses, src, config)
  end

  it "flags `Hash[]` and `::Hash[]` but not a namespaced `Hash`" do
    src = <<~RUBY
      ::Hash[x.to_h.map { |k, v| [foo(k), v] }]
      My::Hash[x.to_h.map { |k, v| [foo(k), v] }]
      ::My::Hash[x.to_h.map { |k, v| [foo(k), v] }]
    RUBY
    expect_lint_parity(*klasses, src, config)
    expect_correction_edits_parity(*klasses, src, config)
    expect_autocorrect_parity(*klasses, src, config)
  end

  it "builds the same edits as stock after a non-ASCII line and with CRLF" do
    src = "x = \"ほげ\"\r\ny.group_by { _1 }.to_h {|k, v| [\"ふが\#{k}\", v]}\r\nHash[z.to_h.map { |k, v| [k.to_s, v] }]\r\n"
    expect_lint_parity(*klasses, src, config)
    expect_correction_edits_parity(*klasses, src, config)
    expect_autocorrect_parity(*klasses, src, config)
  end
end
