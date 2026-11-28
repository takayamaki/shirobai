# frozen_string_literal: true

require "spec_helper"

# Edge-case regression guard for `Lint/DuplicateMethods`.
#
# Quirks probed against stock that the vendor spec does not pin:
#
# - `lookup_constant` failure: `each_ancestor(:class, :module, :casgn)`
#   with a block returns SELF, so an unresolvable `def Const.m` keys on the
#   parser s-expression of the whole defs node — identical bodies collide,
#   different bodies do not.
# - numblock/itblock ancestors are invisible to `parent_module_name`
#   (skipped, not aborting), unlike plain blocks (which abort).
# - only `class_eval` gets the const-receiver treatment; `module_eval` /
#   `class_exec` blocks abort like any other block. A csend
#   (`A&.class_eval`) still counts.
# - attr_* is tracked even inside `if` (stock has no condition check on
#   that path); def/alias/delegator are suppressed.
# - parser appends `&block_pass` as a trailing send argument: `attr :foo,
#   true, &b` has THREE args, so the `true` no longer makes it writable.
# - `Struct.new do ... end` is invisible (not Class/Module).
# - `x = Class.new do ... end` is excluded via the lvasgn parent, but
#   `x = (Class.new do ... end)` is NOT (the parens `begin` breaks the
#   direct-parent check); or-assigns and ivasgns are not excluded either.
# - parser wraps multi-statement bodies in `(begin)`: the anonymous-block
#   scope id is `path:line` for a single-statement def body but nil for a
#   multi-statement one, which changes whether twin anonymous defs collide.
# - a def in the ARGUMENTS of `Class.new(...) do ... end` sits inside the
#   parser block node and joins the anonymous class scope.
# - `for`/`while` bodies are invisible scopes: defs inside them collide
#   with top-level defs.
# - `class << B` (const subject) and `class self::B` produce their probed
#   scope spellings; `class << foo.bar` keys on the subject's selector.
RSpec.describe Shirobai::Cop::Lint::DuplicateMethods do
  include EdgeCaseParity

  let(:config) { RuboCop::ConfigLoader.default_configuration }

  klasses = [
    RuboCop::Cop::Lint::DuplicateMethods,
    Shirobai::Cop::Lint::DuplicateMethods
  ]

  describe "sexp-key fallback for unresolvable const receivers" do
    it "flags identical unresolvable defs (same s-expression)" do
      expect_lint_parity(*klasses, "def B.foo\n  body1\nend\ndef B.foo\n  body1\nend\n", config)
    end

    it "does NOT flag unresolvable defs with different bodies" do
      source = "def B.foo\n  body1\nend\ndef B.foo\n  body2\nend\n"
      expect_lint_parity(*klasses, source, config, expect_offenses: false)
      expect(lint_offenses(klasses.first, source, config)).to be_empty
    end

    it "prefixes the sexp key with the enclosing def name" do
      expect_lint_parity(*klasses,
                         "def outer\n  def B.foo; end\n  def B.foo; end\nend\n",
                         config)
    end

    it "resolves the const through a casgn Class.new ancestor instead" do
      expect_lint_parity(*klasses,
                         "Foo = Class.new do\n  def Foo.x; end\n  def Foo.x; end\nend\n",
                         config)
    end
  end

  describe "scope-frame quirks" do
    it "sees through numblock ancestors" do
      # The itblock twin is version-dependent (bare `it` is a method call
      # before 3.4, making the block a PLAIN one for stock while prism's
      # Latest grammar always sees an itblock); the vendor spec pins it
      # under `:ruby34`, so only the numblock case is differential here.
      expect_lint_parity(*klasses,
                         "class A\n  foo { _1; def x; end }\n  def x; end\nend\n",
                         config)
    end

    it "aborts at a plain block ancestor" do
      source = "class A\n  foo { def x; end }\n  def x; end\nend\n"
      expect_lint_parity(*klasses, source, config, expect_offenses: false)
      expect(lint_offenses(klasses.first, source, config)).to be_empty
    end

    it "counts class_eval with a csend receiver" do
      expect_lint_parity(*klasses,
                         "A&.class_eval do\n  def x; end\n  def x; end\nend\n",
                         config)
    end

    it "does not special-case module_eval or class_exec" do
      ["A.module_eval do\n  def x; end\n  def x; end\nend\n",
       "A.class_exec do\n  def x; end\n  def x; end\nend\n"].each do |source|
        expect_lint_parity(*klasses, source, config, expect_offenses: false)
        expect(lint_offenses(klasses.first, source, config)).to be_empty
      end
    end

    it "collides a def inside a bare class_eval with the enclosing class" do
      expect_lint_parity(*klasses,
                         "class A\n  class_eval do\n    def foo; end\n  end\n  def foo; end\nend\n",
                         config)
    end

    it "ignores Struct.new blocks" do
      source = "Foo = Struct.new(:a) do\n  def x; end\n  def x; end\nend\n"
      expect_lint_parity(*klasses, source, config, expect_offenses: false)
      expect(lint_offenses(klasses.first, source, config)).to be_empty
    end

    it "tracks defs inside for/while bodies at the outer scope" do
      expect_lint_parity(*klasses, "for i in y do\n  def x; end\nend\ndef x; end\n", config)
      expect_lint_parity(*klasses, "while y\n  def x; end\nend\ndef x; end\n", config)
    end

    it "keys `class << B` under the enclosing scope" do
      expect_lint_parity(*klasses,
                         "class A\n  class << B\n    def x; end\n    def x; end\n  end\nend\n",
                         config)
    end

    it "keys `class self::B` with the nil-namespace spelling" do
      expect_lint_parity(*klasses,
                         "class A\n  class self::B\n    def x; end\n    def x; end\n  end\nend\n",
                         config)
    end

    it "keys `class << foo.bar` on the subject selector" do
      expect_lint_parity(*klasses,
                         "class << foo.bar\n  def x; end\n  def x; end\nend\n",
                         config)
    end
  end

  describe "condition handling" do
    it "still tracks attr_* inside a condition" do
      expect_lint_parity(*klasses,
                         "class A\n  if cond\n    attr_reader :foo\n  end\n  def foo; end\nend\n",
                         config)
    end

    it "suppresses def/alias/def_delegator inside a condition" do
      source = "class A\n  def foo; end\n  if cond\n    def foo; end\n    alias foo bar\n" \
               "    def_delegator :x, :foo\n  end\nend\n"
      expect_lint_parity(*klasses, source, config, expect_offenses: false)
      expect(lint_offenses(klasses.first, source, config)).to be_empty
    end
  end

  describe "attr / alias argument quirks" do
    it "treats a block-pass as a trailing attr argument" do
      # `attr :foo, true, &b` has three parser args -> not writable.
      source = "class A\n  attr :foo, true, &b\n  def foo=(v); end\nend\n"
      expect_lint_parity(*klasses, source, config, expect_offenses: false)
      expect(lint_offenses(klasses.first, source, config)).to be_empty
      # ...while the reader itself still collides.
      expect_lint_parity(*klasses,
                         "class A\n  attr :foo, true, &b\n  def foo; end\nend\n",
                         config)
    end

    it "ignores alias_method with string or extra arguments" do
      source = "class A\n  def foo; end\n  alias_method 'foo', 'bar'\n" \
               "  alias_method :foo, :bar, :baz\nend\n"
      expect_lint_parity(*klasses, source, config, expect_offenses: false)
      expect(lint_offenses(klasses.first, source, config)).to be_empty
    end

    it "ignores non-symbol attr arguments" do
      expect_lint_parity(*klasses,
                         "class A\n  attr_reader :a, 'b', :c\n  def a; end\n  def c; end\nend\n",
                         config)
      source = "class A\n  attr_reader 'b'\n  def b; end\nend\n"
      expect_lint_parity(*klasses, source, config, expect_offenses: false)
      expect(lint_offenses(klasses.first, source, config)).to be_empty
    end
  end

  describe "anonymous class blocks" do
    it "excludes lvasgn values but not parenthesized ones" do
      source = "x = Class.new do\n  def q; end\n  def q; end\nend\n"
      expect_lint_parity(*klasses, source, config, expect_offenses: false)
      expect(lint_offenses(klasses.first, source, config)).to be_empty
      expect_lint_parity(*klasses,
                         "x = (Class.new do\n  def q; end\n  def q; end\nend)\n",
                         config)
    end

    it "does not exclude or-assigned or ivar-assigned blocks" do
      expect_lint_parity(*klasses,
                         "Foo ||= Class.new do\n  def x; end\n  def x; end\nend\n",
                         config)
      expect_lint_parity(*klasses,
                         "@x = Class.new do\n  def x; end\n  def x; end\nend\n",
                         config)
    end

    it "keys casgn Class.new WITH args through the anonymous path" do
      expect_lint_parity(*klasses,
                         "Foo = Class.new(Base) do\n  def x; end\n  def x; end\nend\n",
                         config)
    end

    it "collides bare top-level Class.new blocks by key" do
      expect_lint_parity(*klasses,
                         "Class.new do\n  def x; end\nend\nModule.new do\n  def x; end\nend\n",
                         config)
    end

    it "puts defs from the argument list inside the anonymous class" do
      expect_lint_parity(*klasses,
                         "Class.new(def a; end) do\n  def a; end\nend\n",
                         config)
    end

    it "distinguishes single- from multi-statement def bodies (begin wrap)" do
      # Multi-statement bodies lose the path:line scope id, so the twin
      # anonymous defs collide; single-statement bodies keep distinct ids.
      expect_lint_parity(
        *klasses,
        "def m\n  x = 1\n  Class.new { def q; end }\nend\ndef m\n  y = 2\n  Class.new { def q; end }\nend\n",
        config
      )
      single = "def m\n  Class.new { def q; end }\nend\ndef n\n  Class.new { def q; end }\nend\n"
      expect_lint_parity(*klasses, single, config, expect_offenses: false)
      expect(lint_offenses(klasses.first, single, config)).to be_empty
    end

    it "keys sclass-self inside Class.new as Object.x" do
      expect_lint_parity(*klasses,
                         "Class.new do\n  class << self\n    def x; end\n    def x; end\n  end\nend\n",
                         config)
    end
  end

  describe "rescue and ensure scopes" do
    it "allows one redefinition per rescue scope, then flags" do
      expect_lint_parity(
        *klasses,
        "def foo; end\nbegin\n  x\nrescue\n  def foo; end\nend\nbegin\n  y\nrescue\n  def foo; end\nend\n",
        config
      )
    end

    it "treats an ensure-only begin body as the ensure scope" do
      expect_lint_parity(
        *klasses,
        "def foo; end\nbegin\n  def foo; end\nensure\n  def foo; end\nend\ndef foo; end\n",
        config
      )
    end

    it "treats a modifier rescue as the rescue scope" do
      expect_lint_parity(
        *klasses,
        "def foo; end rescue nil\ndef foo; end rescue nil\ndef foo; end\n",
        config
      )
    end
  end

  describe "delegate quirks" do
    let(:as_config) do
      RuboCop::ConfigLoader.merge_with_default(
        RuboCop::Config.new(
          { "AllCops" => { "ActiveSupportExtensionsEnabled" => true } }, "(test)"
        ),
        "(test)"
      )
    end

    it "ignores delegate with a block-pass argument" do
      source = "class A\n  delegate :foo, to: :bar, &b\n  def foo; end\nend\n"
      expect_lint_parity(*klasses, source, as_config, expect_offenses: false)
      expect(lint_offenses(klasses.first, source, as_config)).to be_empty
    end

    it "prefixes with the to: value for prefix: true string targets" do
      expect_lint_parity(*klasses,
                         "class A\n  delegate :foo, to: 'bar', prefix: true\n  def bar_foo; end\nend\n",
                         as_config)
    end

    # 1.92.3 `hash_value` skips non-symbol keys (rubocop#16280); before, a
    # send key raised NoMethodError.
    it "skips a send key when it looks up the prefix" do
      expect_lint_parity(*klasses,
                         "class A\n  delegate :foo, to: :bar, key => 1\n  def foo; end\nend\n",
                         as_config)
    end

    it "does not take a string prefix key as prefix:" do
      expect_lint_parity(*klasses,
                         "class A\n  delegate :foo, to: :bar, 'prefix' => true\n  def foo; end\nend\n",
                         as_config)
    end
  end

  # 1.92.3 `inside_condition?` also looks at `case` / `case_match` ancestors
  # (rubocop#16392), anywhere under them, not only in a branch body.
  describe "case ancestors" do
    it "ignores a def in the case subject" do
      source = "def foo; end\ncase (def foo; end)\nwhen 1 then 2\nend\n"
      expect_lint_parity(*klasses, source, config, expect_offenses: false)
      expect(lint_offenses(klasses.first, source, config)).to be_empty
    end

    it "ignores alias_method and attr defs differently in a case else branch" do
      expect_lint_parity(*klasses,
                         "class A\n  def foo; end\n  case x\n  when 1 then 2\n  else\n    " \
                         "alias_method :foo, :bar\n    attr_reader :foo\n  end\nend\n",
                         config)
    end

    it "ignores a def in a pattern guard branch" do
      source = "def foo; end\ncase x\nin Integer if y\n  def foo; end\nend\n"
      expect_lint_parity(*klasses, source, config, expect_offenses: false)
      expect(lint_offenses(klasses.first, source, config)).to be_empty
    end
  end

  # 1.93 `undef` / `undef_method` / `remove_method` (rubocop#16503) drop the
  # earlier definition. Shapes the vendor spec does not pin:
  #
  # - `undef` skips `dsym` names but still removes its plain names;
  #   `remove_method` needs EVERY argument to be a plain sym/str (a splat,
  #   a block pass or a dstr makes the whole call a no-op).
  # - the removal is not gated on `inside_condition?`, but the key still
  #   carries the enclosing def name (`method_key`), so an `undef` in a
  #   method body removes nothing at class level.
  # - an explicit or safe-navigation receiver is never a removal.
  # - parser hangs `(block (send ...))` above the send, so a call with its
  #   own plain literal block resolves its scope from inside that block:
  #   `parent_module_name` aborts and only `class << foo` still keys. The
  #   same holds for `attr_reader(:a) { }` / `alias_method(:a, :b) { }`.
  # - the deletion hits the cross-file registry: an `undef` in one file
  #   forgets a definition from an earlier file of the same run.
  describe "removal by undef / undef_method / remove_method" do
    def expect_no_lint_offenses(klasses, source, config)
      expect_lint_parity(*klasses, source, config, expect_offenses: false)
      expect(lint_offenses(klasses.first, source, config)).to be_empty
    end

    it "removes every name of a multi-name undef" do
      expect_no_lint_offenses(klasses,
                              "class A\n  def a; end\n  def b; end\n  undef a, b\n  " \
                              "def a; end\n  def b; end\nend\n",
                              config)
    end

    it "skips a dsym name but removes the plain ones of the same undef" do
      expect_lint_parity(*klasses,
                         "class A\n  def a; end\n  def b; end\n  undef :\"a\#{x}\", b\n  " \
                         "def a; end\n  def b; end\nend\n",
                         config)
    end

    it "removes with a quoted symbol and an escaped string" do
      expect_no_lint_offenses(klasses,
                              "class A\n  def a; end\n  def b; end\n  undef :\"a\"\n  " \
                              "remove_method \"\\x62\"\n  def a; end\n  def b; end\nend\n",
                              config)
    end

    it "removes with mixed symbol and string arguments" do
      expect_no_lint_offenses(klasses,
                              "class A\n  def a; end\n  def b; end\n  undef_method :a, 'b'\n  " \
                              "def a; end\n  def b; end\nend\n",
                              config)
    end

    [
      ["a splat", "remove_method :a, *rest"],
      ["a block pass", "remove_method :a, &blk"],
      ["a dstr", "remove_method \"a\#{x}\""],
      ["no argument", "remove_method"],
      ["a self receiver", "self.remove_method :a"],
      ["a safe-navigation receiver", "self&.undef_method :a"]
    ].each do |label, call|
      it "does not remove with #{label}" do
        expect_lint_parity(*klasses, "class A\n  def a; end\n  #{call}\n  def a; end\nend\n", config)
      end
    end

    it "removes inside a conditional" do
      expect_no_lint_offenses(klasses,
                              "class A\n  def a; end\n  def b; end\n  if c\n    remove_method :a\n  " \
                              "end\n  c ? (undef b) : nil\n  def a; end\n  def b; end\nend\n",
                              config)
    end

    it "does not remove from inside a method body" do
      expect_lint_parity(*klasses,
                         "class A\n  def a; end\n  def x\n    undef a\n  end\n  def a; end\nend\n",
                         config)
    end

    it "removes a nested def keyed under the same enclosing def" do
      expect_lint_parity(*klasses,
                         "def o\n  def a; end\n  undef a\n  def a; end\n  def a; end\nend\n",
                         config)
    end

    it "does not remove from a nested class" do
      expect_lint_parity(*klasses,
                         "class A\n  def a; end\n  class B\n    undef a\n  end\n  def a; end\nend\n",
                         config)
    end

    it "removes at the top level" do
      expect_no_lint_offenses(klasses, "def a; end\nundef a\ndef a; end\n", config)
    end

    it "removes a singleton method through class << self" do
      expect_no_lint_offenses(klasses,
                              "class A\n  def self.a; end\n  class << self\n    undef a\n  " \
                              "end\n  def self.a; end\nend\n",
                              config)
    end

    it "removes inside an anonymous class block" do
      expect_lint_parity(*klasses,
                         "def m\n  Class.new do\n    def a; end\n    remove_method :a\n    " \
                         "def a; end\n    def a; end\n  end\nend\n",
                         config)
    end

    it "removes inside a class << self of an anonymous class block" do
      expect_lint_parity(*klasses,
                         "Class.new do\n  class << self\n    def a; end\n    undef a\n    " \
                         "def a; end\n    def a; end\n  end\nend\n",
                         config)
    end

    it "does not remove from inside a plain block" do
      expect_lint_parity(*klasses,
                         "class A\n  def a; end\n  included do\n    undef a\n  end\n  def a; end\nend\n",
                         config)
    end

    it "removes from inside a numbered-parameter block" do
      expect_no_lint_offenses(klasses,
                              "class A\n  def a; end\n  foo { _1; undef a }\n  def a; end\nend\n",
                              config)
    end

    it "removes from a Const.class_eval block" do
      expect_no_lint_offenses(klasses,
                              "class A\n  def a; end\nend\nA.class_eval do\n  remove_method :a\n" \
                              "end\nclass A\n  def a; end\nend\n",
                              config)
    end

    it "keeps the rescue scope bookkeeping after a removal" do
      expect_lint_parity(*klasses,
                         "class A\n  def a; end\n  begin\n    undef a\n  rescue\n    def a; end\n" \
                         "  end\n  def a; end\nend\n",
                         config)
    end

    it "removes a non-ASCII name" do
      expect_lint_parity(*klasses,
                         "class A\n  def \u00fc; end\n  undef \u00fc\n  def \u00fc; end\n  " \
                         "def \u00fc; end\nend\n",
                         config)
    end

    it "removes with CRLF line endings" do
      expect_lint_parity(*klasses,
                         "class A\r\n  def a; end\r\n  undef a\r\n  def a; end\r\n  def a; end\r\nend\r\n",
                         config)
    end

    it "does not remove when the call has its own literal block" do
      expect_lint_parity(*klasses,
                         "class A\n  def a; end\n  remove_method(:a) { }\n  def a; end\nend\n",
                         config)
    end

    it "still removes through class << foo when the call has its own literal block" do
      expect_no_lint_offenses(klasses,
                              "class << foo\n  def a; end\n  remove_method(:a) { }\n  def a; end\nend\n",
                              config)
    end

    it "does not define with attr_reader or alias_method carrying a literal block" do
      expect_no_lint_offenses(klasses,
                              "class A\n  def a; end\n  attr_reader(:a) { }\n  " \
                              "alias_method(:a, :b) do end\nend\n",
                              config)
    end

    it "forgets a definition from an earlier file of the same run" do
      sources = ["class A\n  def a; end\nend\n",
                 "class A\n  undef a\n  def a; end\nend\n",
                 "class A\n  def a; end\nend\n"]
      results = klasses.map do |klass|
        cop = klass.new(config)
        sources.each_with_index.flat_map do |source, i|
          processed = RuboCop::ProcessedSource.new(source, RuboCop::TargetRuby::DEFAULT_VERSION,
                                                   "file#{i}.rb")
          processed.config = config
          processed.registry = RuboCop::Cop::Registry.global
          RuboCop::Cop::Commissioner.new([cop]).investigate(processed).offenses.map do |o|
            [i, o.location.begin_pos, o.message]
          end
        end
      end
      expect(results.first.size).to eq(1)
      expect(results.last).to eq(results.first)
    end
  end
end
