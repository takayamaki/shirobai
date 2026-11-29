# frozen_string_literal: true

require "spec_helper"

# The `empty_lines` insert arm of `EmptyLineCorrector` (rubocop#16138, 1.92.2):
# stock now replaces the newline before the offense line with `"\n\n"`
# instead of inserting a `"\n"` before it. The final bytes are the same, so
# only the edit list (`Offense#corrections`) tells the two apart.
RSpec.describe Shirobai::Cop::Layout::EmptyLinesAroundModuleBody do
  include EdgeCaseParity

  klasses = [
    RuboCop::Cop::Layout::EmptyLinesAroundModuleBody,
    Shirobai::Cop::Layout::EmptyLinesAroundModuleBody
  ]

  def body_config(style)
    RuboCop::ConfigLoader.merge_with_default(
      RuboCop::Config.new({ "Layout/EmptyLinesAroundModuleBody" => { "EnforcedStyle" => style } }, "(test)"),
      "(test)"
    )
  end

  it "builds the same edits as stock for a missing blank line at both ends" do
    source = "module Foo\n  bar\nend\n"
    config = body_config("empty_lines")
    expect_lint_parity(*klasses, source, config)
    expect_correction_edits_parity(*klasses, source, config)
    expect_autocorrect_parity(*klasses, source, config)
  end

  it "builds the same edits as stock for the empty_lines_special style" do
    source = "module Foo\n  bar\n\n  def baz; end\nend\n"
    config = body_config("empty_lines_special")
    expect_lint_parity(*klasses, source, config)
    expect_correction_edits_parity(*klasses, source, config)
    expect_autocorrect_parity(*klasses, source, config)
  end

  it "builds the same edits as stock after a non-ASCII line and with CRLF" do
    source = "module Foo\r\n  \"ほげ\"\r\n  bar\r\nend\r\n"
    config = body_config("empty_lines")
    expect_lint_parity(*klasses, source, config)
    expect_correction_edits_parity(*klasses, source, config)
    expect_autocorrect_parity(*klasses, source, config)
  end
end

# 1.93 (rubocop#16436): a statement on the `module` line (see the class body
# edge cases for the rule).
RSpec.describe Shirobai::Cop::Layout::EmptyLinesAroundModuleBody, "statement on the module line" do
  include EdgeCaseParity

  klasses = [
    RuboCop::Cop::Layout::EmptyLinesAroundModuleBody,
    Shirobai::Cop::Layout::EmptyLinesAroundModuleBody
  ]

  def body_config(style)
    RuboCop::ConfigLoader.merge_with_default(
      RuboCop::Config.new({ "Layout/EmptyLinesAroundModuleBody" => { "EnforcedStyle" => style } }, "(test)"),
      "(test)"
    )
  end

  source = <<~RUBY
    module A; do_something

      def x; end

    end
    module B; a

      # c
      def x; end
    end
    module D; a; def y; end

      b

    end
    module E; a

      private
      def x; end
    end
    module G; def x; end

    end
    module I; a; b

    end
    module J; module K; end

    end
  RUBY

  %w[empty_lines_special empty_lines no_empty_lines empty_lines_except_namespace].each do |style|
    it "matches stock on module-line statements (#{style})" do
      config = body_config(style)
      expect_lint_parity(*klasses, source, config)
      expect_correction_edits_parity(*klasses, source, config)
      expect_autocorrect_parity(*klasses, source, config)
    end
  end

  it "matches stock after a non-ASCII line and with CRLF" do
    crlf = "module A; \"ほげ\"\r\n\r\n  def x; end\r\n\r\nend\r\nmodule B; \"ふが\"\r\n  def x; end\r\nend\r\n"
    config = body_config("empty_lines_special")
    expect_lint_parity(*klasses, crlf, config)
    expect_correction_edits_parity(*klasses, crlf, config)
    expect_autocorrect_parity(*klasses, crlf, config)
  end
end
