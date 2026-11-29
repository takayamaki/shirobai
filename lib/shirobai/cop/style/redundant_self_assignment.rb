# frozen_string_literal: true

module Shirobai
  module Cop
    module Style
      # Drop-in Rust reimplementation of `Style/RedundantSelfAssignment`.
      #
      # Detection happens in Rust; Ruby turns each tuple into an offense and
      # a `corrector.remove` op. `METHODS_RETURNING_SELF` is closed and copied
      # verbatim into the Rust rule, so the cop is config-less (`bundle_args`
      # returns `[]`).
      #
      # Since 1.93 (rubocop#16502) stock corrects both arms the same way: it
      # removes the prefix from the node start to the rhs start, unless that
      # prefix holds a heredoc opener, a string end, or a comment
      # (`unsafe_prefix?`, verbatim below on the parser tokens).
      # * `kind = 0` (variable assignment, `var = var.<METHOD!>(...)`): the
      #   prefix is `[range_start, rhs_start)`.
      # * `kind = 1` (setter, `obj.foo = obj.foo.<METHOD!>(...)`): the prefix
      #   is `[range_start, range_end)` (`range_end` is the first argument
      #   start). Rust reports a candidate only: stock binds `obj` twice in
      #   its pattern, so both receivers must be equal parser ASTs (`==`
      #   ignores locations and quoting but sees heredoc bodies). The wrapper
      #   locates the setter node (`[range_start, rhs_end)`) and runs stock's
      #   matcher on it.
      class RedundantSelfAssignment < RuboCop::Cop::Base
        extend RuboCop::Cop::AutoCorrector

        MSG = "Redundant self assignment detected. " \
              "Method `%<method_name>s` modifies its receiver in place."

        def self.cop_name = "Style/RedundantSelfAssignment"
        def self.badge = RuboCop::Cop::Badge.parse("Style/RedundantSelfAssignment")

        # Config-less from the Rust side — the destructive method set is a
        # closed list in `crates/shirobai-core/src/rules/redundant_self_assignment.rs`.
        def self.bundle_args(_config) = []

        # Verbatim from stock 1.93 (the method name check already ran in Rust).
        # @!method redundant_self_assignment?
        def_node_matcher :redundant_self_assignment?, <<~PATTERN
          (call
            %1 _
            (call
              (call
                %1 %2)
              ...))
        PATTERN

        def on_new_investigation
          offenses = Dispatch.offenses_for(processed_source, config, :redundant_self_assignment)
          return if offenses.empty?

          off = SourceOffsets.for(processed_source.buffer.source)
          buffer = processed_source.buffer
          setters = locate_setters(offenses, off)

          offenses.each do |op_start, op_end, method_name, kind, range_start, range_end, rhs_start, rhs_end|
            next if kind == 1 && !redundant_assignment?(setters[[off[range_start], off[rhs_end]]])

            op_range = Parser::Source::Range.new(buffer, off[op_start], off[op_end])
            message = format(MSG, method_name: method_name)
            add_offense(op_range, message: message) do |corrector|
              prefix_end = kind == 0 ? rhs_start : range_end
              prefix = Parser::Source::Range.new(buffer, off[range_start], off[prefix_end])
              corrector.remove(prefix) unless unsafe_prefix?(prefix)
            end
          end
        end

        private

        def locate_setters(offenses, off)
          ranges = offenses.filter_map do |_, _, _, kind, range_start, _, _, rhs_end|
            [off[range_start], off[rhs_end]] if kind == 1
          end
          return {} if ranges.empty?

          NodeLocator.locate(processed_source, ranges)
        end

        def redundant_assignment?(node)
          return false unless node&.call_type?

          receiver_name = node.method_name.to_s.delete_suffix("=").to_sym
          redundant_self_assignment?(node, node.receiver, receiver_name)
        end

        # Verbatim from stock 1.93.
        def unsafe_prefix?(range)
          return false if range.single_line? && !range.source.include?("<<")

          processed_source.tokens_within(range).any? do |token|
            case token.type
            when :tSTRING_BEG, :tXSTRING_BEG then token.text.start_with?("<<")
            when :tSTRING_END then true
            else token.comment?
            end
          end
        end
      end
    end
  end
end
