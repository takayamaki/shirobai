# frozen_string_literal: true

require "spec_helper"

# Edge-case regression guard for `Layout/LineLength` autocorrect on a
# single-line method call that carries a MULTI-LINE block.
#
# Prism attaches the block to the `CallNode`, so the call's own location spans
# through the block's `end`. The parser gem models the same code as
# `(block (send ...) ...)` and stock's `already_on_multiple_lines?` asks
# `multiline?` on the SEND node only — which stops before the block. A
# single-line send with a multi-line block is therefore still breakable in
# stock (the corrector inserts a newline inside the argument list), and the
# Rust rule must measure the send part, not the whole block expression.
# Found as a corpus divergence on fluentd (`op.on(...) {|s| ... }`) and
# redmine (`with_settings :a => ..., :b => 1 do ... end`).
#
# Also guards two more shapes found on mastodon:
# - `rescue A, B, C => e` — parser wraps the exception list in an implicit
#   array node that CheckLineBreakable can break; prism has no such node.
# - a single-line `{ ... }` block on a multi-line receiver chain —
#   BlockNode#single_line? only compares the `{` and `}` lines, and the
#   block claim OVERWRITES earlier claims on the same line.
RSpec.describe Shirobai::Cop::Layout::LineLength do
  include EdgeCaseParity

  klasses = [
    RuboCop::Cop::Layout::LineLength,
    Shirobai::Cop::Layout::LineLength
  ]

  let(:default_config) { RuboCop::ConfigLoader.default_configuration }
  let(:max40_config) do
    config_with(default_config, "Layout/LineLength", "Max" => 40)
  end

  it "breaks a parenthesized call with a multi-line brace block" do
    src = <<~RUBY
      op.on('-s', "--setup DIR", "install it") {|s|
        s
      }
    RUBY
    expect_lint_parity(*klasses, src, max40_config)
    expect(expect_autocorrect_parity(*klasses, src, max40_config))
      .to eq(<<~RUBY)
        op.on('-s', "--setup DIR",#{trailing_space}
        "install it") {|s|
          s
        }
      RUBY
  end

  it "breaks a parenthesized call with a multi-line do block" do
    src = <<~RUBY
      foo.bar(alpha_one, beta_two_beta, gamma_three) do |x|
        x
      end
    RUBY
    expect_lint_parity(*klasses, src, max40_config)
    expect(expect_autocorrect_parity(*klasses, src, max40_config))
      .to eq(<<~RUBY)
        foo.bar(alpha_one, beta_two_beta,#{trailing_space}
        gamma_three) do |x|
          x
        end
      RUBY
  end

  it "breaks an unparenthesized call with a multi-line do block" do
    # Unparenthesized call: the first element is never moved, so the break
    # lands before the SECOND keyword pair.
    src = <<~RUBY
      with_settings :aa => ['bb', 'cc'], :dd => 1 do
        x
      end
    RUBY
    expect_lint_parity(*klasses, src, max40_config)
    expect(expect_autocorrect_parity(*klasses, src, max40_config))
      .to eq(<<~RUBY)
        with_settings :aa => ['bb', 'cc'],#{trailing_space}
        :dd => 1 do
          x
        end
      RUBY
  end

  it "breaks a rescue clause with multiple exception classes" do
    # parser wraps `rescue A, B, C` exception lists in an implicit array node
    # and CheckLineBreakable treats it as a breakable collection. Prism keeps
    # the exceptions as a bare NodeList on RescueNode, so the rule has to
    # synthesize the collection. Found on mastodon remotable.rb.
    src = <<~RUBY
      begin
        foo
      rescue Aaa::BbbError, Ccc::DddError, Eee::FffError => e
        bar
      end
    RUBY
    expect_lint_parity(*klasses, src, max40_config)
    expect(expect_autocorrect_parity(*klasses, src, max40_config))
      .to eq(<<~RUBY)
        begin
          foo
        rescue Aaa::BbbError, Ccc::DddError,#{trailing_space}
        Eee::FffError => e
          bar
        end
      RUBY
  end

  it "breaks a rescue clause whose first entry is a splat" do
    # mastodon fetch_resource_service shape: `rescue *ERRORS, A, B => e`.
    # The splat is just the first element of the implicit array.
    src = <<~RUBY
      begin
        foo
      rescue *SOME_CONNECTION_ERRORS, Aaa::BbbError, Ccc::DddError => e
        bar
      end
    RUBY
    expect_lint_parity(*klasses, src, max40_config)
    expect(expect_autocorrect_parity(*klasses, src, max40_config))
      .to eq(<<~RUBY)
        begin
          foo
        rescue *SOME_CONNECTION_ERRORS,#{trailing_space}
        Aaa::BbbError, Ccc::DddError => e
          bar
        end
      RUBY
  end

  it "claims a single-line brace block hanging off a multi-line receiver" do
    # BlockNode#single_line? compares only the `{` and `}` lines — the
    # receiver may span any number of lines. The claim goes to the block
    # EXPRESSION's first line (the receiver line), while the insertion point
    # sits after the `|args|` on a later line. The block path has no
    # line-with-comment guard, so the trailing comment does not suppress it.
    # Found on mastodon feed_manager.rb.
    #
    # `fresh_cop_per_pass`: the claimed line (the receiver line) stays over
    # Max after the correction, so pass 2 re-registers its offense; a REUSED
    # stock cop instance would then crash on its stale breakable map (stock
    # never resets it). The real CLI runs a fresh cop per pass.
    src = <<~RUBY
      long_variable_name_one ||
        ((abc[:key][1] || []) + [xyz])          # trailing comment
          .any? { |target_id| abc[:blocking][target_id] } ||
        other_value
    RUBY
    expect_lint_parity(*klasses, src, max40_config)
    expect(expect_autocorrect_parity(*klasses, src, max40_config, fresh_cop_per_pass: true))
      .to eq(<<~RUBY)
        long_variable_name_one ||
          ((abc[:key][1] || []) + [xyz])          # trailing comment
            .any? { |target_id|
         abc[:blocking][target_id] } ||
          other_value
      RUBY
  end

  it "lets a block claim overwrite an earlier semicolon claim" do
    # Stock claims semicolons in on_new_investigation, then the node walk's
    # block handler ASSIGNS (not write-once) — a block on the same line wins.
    src = "aaa = 1; bbb.ccc_ddd(eee).fff { |g| g * 27 }\n"
    expect_lint_parity(*klasses, src, max40_config)
    expect(expect_autocorrect_parity(*klasses, src, max40_config))
      .to eq("aaa = 1; bbb.ccc_ddd(eee).fff { |g|\n g * 27 }\n")
  end

  it "still declines a rescue clause whose exception list is multi-line" do
    src = <<~RUBY
      begin
        foo
      rescue Aaa::BbbError,
             Ccc::DddError, Eee::FffError, Ggg::HhhError => e
        bar
      end
    RUBY
    expect_lint_parity(*klasses, src, max40_config)
    expect(expect_autocorrect_parity(*klasses, src, max40_config)).to eq(src)
  end

  it "still declines when the send part itself is multi-line" do
    # Args already span two lines: `already_on_multiple_lines?` is true on the
    # SEND node itself, so neither arm may break the long second line.
    src = <<~RUBY
      foo.bar(alpha_one, beta_two_beta_beta_x,
              gamma_three_gamma_long_name_yy) do |x|
        x
      end
    RUBY
    expect_lint_parity(*klasses, src, max40_config)
    expect(expect_autocorrect_parity(*klasses, src, max40_config)).to eq(src)
  end

  it "can pick the trailing block-pass argument as the breakable element (fluentd out_forward)" do
    # parser-gem's `send.arguments` includes the block-pass argument as the
    # last element, so `extract_first_element_over_column_limit` can choose
    # `&method(:x)` and stock breaks right before it. prism keeps the block
    # argument in `CallNode#block()` — dropping it makes shirobai break one
    # element earlier.
    src = <<~RUBY
      def start
        timer_execute(:out_forward_keep_alived_socket_watcher, @keep_alive_watcher_interval, &method(:on_purge_obsolete_socks))
      end
    RUBY
    expect_lint_parity(*klasses, src, default_config)
    expect_autocorrect_parity(*klasses, src, default_config)
  end

  it "keeps the trailing kwargs hash unflattened when a block-pass follows (fluentd in_exec)" do
    # `process_args` only splices a braceless keyword hash when it is the
    # LAST argument. With a block-pass after it, parser-gem's last argument
    # is the block-pass, so the hash stays one element and stock breaks
    # before the WHOLE hash — not between its pairs.
    src = <<~RUBY
      child_process_execute(:exec_input, @command, interval: @run_interval, wait_timeout: @command_timeout, **options, &method(:run))
    RUBY
    expect_lint_parity(*klasses, src, default_config)
    expect_autocorrect_parity(*klasses, src, default_config)
  end

  it "keeps a send inside a block breakable when the block's call has multi-line args (mastodon accounts_index)" do
    # parser wraps a call-with-block in a `(block (send) args body)` node:
    # from inside the block body, the SEND is NOT an ancestor, so its
    # (multi-line) argument list cannot trigger
    # `contained_by_multiline_collection_that_could_be_broken_up?`. prism
    # hangs the block off the CallNode, so a naive ancestor stack sees the
    # call's collection frame from inside the block and wrongly suppresses
    # the inner send's breakable claim.
    src = <<~RUBY
      foo(aa, bb: 1, cc: lambda { |x|
        yy
      }) { bar :dd, ee: 222, ff: 333, gg: 444 }
    RUBY
    expect_lint_parity(*klasses, src, max40_config)
    expect_autocorrect_parity(*klasses, src, max40_config)
  end

  it "spans the whole breakable element so same-round edits inside it survive the merge" do
    # `Team#autocorrect` merges every cop's corrector into one TreeRewriter.
    # Stock's breakable insertion is recorded against the chosen element
    # node's FULL source range, so another cop's edit inside the element
    # (here Style/HashSyntax rewriting the rocket) nests as a compatible
    # child. A 1-byte insertion range instead sits inside the HashSyntax
    # replacement and raises ClobberingError, dropping the whole HashSyntax
    # corrector for the round — the `-a` trees then drift (redmine
    # watchers_controller GuardClause/IfUnlessModifier flip).
    src = "foo :aaaaaaaaaaaaaaaaaaaaaa, :bbbbbbbbbbbbbbbbbbbbbb, " \
          ":cccccccccccccccccccccc => 1, :dddddddddddddddddddddd => 'pad_pad_pad_pad_pad'\n"
    expect(src.chomp.length).to be > 120 # the fixture must be a LineLength candidate
    stock = one_team_round(
      [RuboCop::Cop::Layout::LineLength, RuboCop::Cop::Style::HashSyntax], src, default_config
    )
    shirobai = one_team_round(
      [Shirobai::Cop::Layout::LineLength, Shirobai::Cop::Style::HashSyntax], src, default_config
    )
    expect(stock).to include("cccccccccccccccccccccc: 1") # HashSyntax survived
    expect(shirobai).to eq(stock)
  end

  def trailing_space
    " "
  end


  # 1.92 string splitting and breakable-node changes, probed against stock.
  context "with SplitStrings (1.92)" do
    let(:split_config) do
      config_with(default_config, "Layout/LineLength", "Max" => 40, "SplitStrings" => true)
    end

    {
      "splits a multibyte string into several pieces in one pass" =>
        "x = '#{'あ' * 100}'\n",
      "lets a block inside an interpolation claim the line before a later string part" =>
        "x = \"#{'a' * 30} \#{foo.map { |y| y }} bbbbbbbbbbbbbbbbbbb\"\n",
      "splits a string part of an interpolated string inside an array" =>
        "foo([\"#{'a' * 20} \#{b} #{'c ' * 20}\"])\n",
      "skips an interpolation preceded only by blanks" =>
        "x = \"   \#{foo(1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13)} bbbbbb\"\n",
      "does not break after an element that holds a nested heredoc" =>
        "foo({ a: bar(<<~A), b: baz_baz_baz_baz, c: qux_qux_qux_qux })\n  a\nA\n",
      "keeps the first parameter of an unparenthesized singleton method definition" =>
        "def self.foo aaaaaaaaaaaaa, bbbbbbbbbbbbbbb, ccccccc\nend\n"
    }.each do |title, src|
      it title do
        expect_lint_parity(*klasses, src, split_config)
        expect_autocorrect_parity(*klasses, src, split_config)
      end
    end

    it "does not break before a nested array when array brackets are compact" do
      config = config_with(split_config, "Layout/SpaceInsideArrayLiteralBrackets",
                           "EnforcedStyle" => "compact")
      src = "x = [[1, 2, 3, 4, 5, 6, 7], [8, 9, 10, 11, 12, 13, 14, 15]]\n"
      expect_lint_parity(*klasses, src, config)
      expect_autocorrect_parity(*klasses, src, config)
    end
  end
  # 1.92.2 `after_heredoc_opener?` (rubocop#16139): a break point that sits
  # after a heredoc opener on the same line is dropped (breaking there would
  # put code on the heredoc body's first line). Every claim kind is covered:
  # node, semicolon, block, lambda, string; and claims BEFORE the opener
  # still apply.
  context "with code after a heredoc opener (rubocop#16139)" do
    let(:split_config) do
      config_with(default_config, "Layout/LineLength", "Max" => 40, "SplitStrings" => true)
    end

    {
      "drops a block claim after the opener" =>
        "do_something(<<~X, items.map { |item| item.to_s })\n  text\nX\n",
      "drops a lambda claim after the opener" =>
        "do_something(<<~X, -> { items.map(&:to_s).compact })\n  text\nX\n",
      "drops a semicolon claim after the opener" =>
        "str = <<~X; do_something_else(foo, bar, baz)\n  text\nX\n",
      "keeps a semicolon claim before the opener" =>
        "foo = 1; str = do_something(<<~X, bar, baz, qux)\n  text\nX\n",
      "keeps a block claim before the opener" =>
        "items.map { |item| item.to_s }.join(<<~X, aaaaaaa)\n  text\nX\n",
      "drops a node claim after the opener" =>
        "do_something(<<~X) + do_something_else(foo, bar, baz)\n  text\nX\n",
      "breaks an array before the heredoc element" =>
        "[foo, bar, baz, <<~X, items.map { |item| item }]\n  text\nX\n",
      "drops a hash pair claim after the opener" =>
        "foo(a: <<~X, b: items.map { |i| i }, c: 1234567)\n  text\nX\n",
      "drops a string split after the opener" =>
        "do_something(<<~X) + 'foo bar baz qux quux corge'\n  text\nX\n",
      "drops a multibyte string split after a squiggly opener" =>
        "do_something(<<~X) + 'あいう えおか きくけ こさし すせそ たちつ'\n  text\nX\n",
      "keeps a multibyte string split before the opener" =>
        "x = 'あいう えおか きくけ こさし すせそ たちつ てと' + foo(<<~X)\n  text\nX\n",
      "drops an interpolated string split after the opener" =>
        "do_something(<<~X) + \"foo bar baz \#{qux} quux corge\"\n  text\nX\n",
      "drops a claim after a dash opener" =>
        "do_something(<<-X, items.map { |item| item.to_s })\n  text\n  X\n",
      "drops a claim after a bare opener" =>
        "do_something(<<X, items.map { |item| item.to_s })\ntext\nX\n",
      "drops a claim after a backtick opener" =>
        "do_something(<<~`X`, items.map { |item| item.to_s })\n  ls\nX\n",
      "drops a claim after an opener inside an interpolation" =>
        "x = \"\#{<<~X}\" + items.map { |item| item.to_s }.join\n  text\nX\n",
      "uses the leftmost of two openers on the line" =>
        "foo(aaaaaaaaaa, <<~A, <<~B, items.map { |i| i })\n  a\nA\n  b\nB\n",
      "claims a block whose receiver holds a heredoc on an earlier line" =>
        "<<~X\n  text\nX\n  .lines.map { |line| line.strip.upcase.squeeze.chomp }\n"
    }.each do |title, src|
      it title do
        expect_lint_parity(*klasses, src, split_config)
        expect_autocorrect_parity(*klasses, src, split_config, fresh_cop_per_pass: true)
      end

      it "#{title} (CRLF)" do
        crlf = src.gsub("\n", "\r\n")
        expect_lint_parity(*klasses, crlf, split_config)
        expect_autocorrect_parity(*klasses, crlf, split_config, fresh_cop_per_pass: true)
      end
    end

    it "builds the same edits for the array broken before the heredoc element" do
      src = "[foo, bar, baz, <<~X, items.map { |item| item }]\n  text\nX\n"
      expect_correction_edits_parity(*klasses, src, split_config)
    end

    it "builds the same edits for a semicolon claim before the opener" do
      src = "foo = 1; str = do_something(<<~X, bar, baz, qux)\n  text\nX\n"
      expect_correction_edits_parity(*klasses, src, split_config)
    end
  end

  def config_with(base, cop_name, overrides)
    hash = base.to_h.dup
    hash[cop_name] = (hash[cop_name] || {}).merge(overrides)
    RuboCop::Config.new(hash, base.loaded_path)
  end
end

# 1.93 (rubocop#16322 / #16505): the endless-method correction puts the body
# and `end` on lines of their own, so stock skips it when a heredoc opener
# sits on the first line before the body, or on the last line before the
# method end. Openers include `<<~`X`` (xstr) and heredocs nested in an
# interpolation; an opener after the method end on the last line does not
# block the correction.
RSpec.describe Shirobai::Cop::Layout::LineLength, "endless method with a heredoc" do
  include EdgeCaseParity

  klasses = [
    RuboCop::Cop::Layout::LineLength,
    Shirobai::Cop::Layout::LineLength
  ]

  # Endless methods need a 3.0+ parser.
  before { stub_const("RuboCop::TargetRuby::DEFAULT_VERSION", 3.4) }

  let(:config) do
    base = RuboCop::ConfigLoader.default_configuration
    hash = base.to_h.dup
    hash["Layout/LineLength"] = hash["Layout/LineLength"].merge("Max" => 80)
    RuboCop::Config.new(hash, base.loaded_path)
  end

  [
    "def very_long_method_name = some_long_method_name_that_exceeds_the_maximum(<<~`TEXT`)\n  text\nTEXT\n",
    "def very_long_method_name = some_long_method_name_that_exceeds_the_maxim(\"\#{<<~TEXT}\")\n  text\nTEXT\n",
    "def very_long_method_name = some_long_method_name_that_exceeds_the.then do |x| x end; foo(<<~C)\n  c\nC\n",
    "def very_long_method_name = some_long_method_name_that_exceeds_the_max.then do |x|\n  x\nend; foo(<<~C)\n  c\nC\n",
    "def very_long_method_name = some_long_method_name_that_exceeds_the_max.then do |x|\n  x\nfoo(<<~C) end\n  c\nC\n",
    "def self.very_long_method_name(a = <<~D) = some_long_method_name_that_exceeds_the(a)\n  d\nD\n",
    "x = \"ほげ\"\r\ndef very_long_method_name = some_long_method_name_that_exceeds_the_maximum(<<~TEXT)\r\n  text\r\nTEXT\r\n",
    "x = \"ほげ\"\r\ndef very_long_method_name = some_long_method_name_that_exceeds_the_maximum.then do |x|\r\n  x\r\nend\r\n"
  ].each do |src|
    it "matches stock for #{src.inspect}" do
      expect_lint_parity(*klasses, src, config)
      # Some shapes have no edit at all, so compare without the non-empty guard.
      expect(correction_edits(klasses[1], src, config)).to eq(correction_edits(klasses[0], src, config))
      expect_autocorrect_parity(*klasses, src, config, fresh_cop_per_pass: true)
    end
  end
end
