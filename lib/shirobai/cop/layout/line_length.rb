# frozen_string_literal: true

module Shirobai
  module Cop
    module Layout
      # Drop-in Rust reimplementation of `Layout/LineLength` (detection only).
      #
      # The per-line scan over every line of the file happens in Rust, which
      # returns only the lines that exceed `Max` (plus the heredoc delimiter for
      # lines inside a heredoc body). Ruby then applies the regex-based
      # exemptions (`AllowedPatterns`, `AllowURI`, `AllowQualifiedName`, cop
      # directives, RBS annotations) that rely on Ruby's `URI`/`Regexp`, reusing
      # the upstream mixins so the offense ranges match exactly. Candidates and
      # breakables come from the per-file bundled run (`Shirobai::Dispatch`);
      # the regex exemptions run after the ext call either way, so this cop is
      # always bundle-eligible.
      class LineLength < RuboCop::Cop::Base
        include RuboCop::Cop::CheckLineBreakable
        include RuboCop::Cop::AllowedPattern
        include RuboCop::Cop::RangeHelp
        include RuboCop::Cop::LineLengthHelp
        include RuboCop::Cop::EndlessMethodRewriter
        extend RuboCop::Cop::AutoCorrector

        exclude_limit "Max"

        MSG = "Line is too long. [%<length>d/%<max>d]"

        def self.cop_name = "Layout/LineLength"
        def self.badge = RuboCop::Cop::Badge.parse("Layout/LineLength")

        # Packed args for the bundled run: `[max, tab_width, split_strings]`.
        # `tab_width` replicates `LineLengthHelp#tab_indentation_width`
        # (`Layout/IndentationStyle` width, falling back to
        # `Alignment#configured_indentation_width`). `Max` defaults to 120
        # (default.yml) so a config that does not mention this cop still packs
        # cleanly; the computed slice is discarded in that case.
        def self.bundle_args(config)
          cop_config = config.for_badge(badge)
          tab_width = config.for_cop("Layout/IndentationStyle")["IndentationWidth"] ||
                      cop_config["IndentationWidth"] ||
                      config.for_cop("Layout/IndentationWidth")["Width"] || 2
          flags = (cop_config["SplitStrings"] ? 1 : 0) | (compact_array_brackets_enforced?(config) ? 2 : 0)
          [cop_config["Max"] || 120, tab_width, flags]
        end

        # Stock 1.92 `compact_array_brackets_enforced?`.
        def self.compact_array_brackets_enforced?(config)
          return false unless config.cop_enabled?("Layout/SpaceInsideArrayLiteralBrackets")

          config.for_cop("Layout/SpaceInsideArrayLiteralBrackets")["EnforcedStyle"] == "compact"
        end

        # `LineLengthHelp#uri_regexp` memoizes per cop instance, and the real
        # CLI builds a fresh cop per file — so stock rebuilds the same Regexp
        # (an expensive `URI` parser call) for every file with a candidate
        # line. The regexp depends only on the cop's `URISchemes`, so share it
        # per cop-config object instead.
        def self.uri_regexp_for(cop_config)
          @uri_regexp_cache ||= {}.compare_by_identity
          @uri_regexp_cache[cop_config] ||= begin
            parser = defined?(URI::RFC2396_PARSER) ? URI::RFC2396_PARSER : URI::DEFAULT_PARSER
            schemes = cop_config["URISchemes"]
            regexp = parser.make_regexp(schemes)

            # `make_regexp` in uri 1.1.0+ matches schemes case-insensitively, which
            # makes constant paths like `Http::UploadedFile` look like URIs. Require
            # the exact case given in `URISchemes` (stock `LineLengthHelp#uri_regexp`).
            schemes ? /(?=#{Regexp.union(schemes)}:)#{regexp}/ : regexp
          end
        end

        def on_new_investigation
          candidates = Dispatch.offenses_for(processed_source, config, :line_length)

          # Breakable (autocorrection) data must be installed even in lint mode:
          # with AutoCorrect defaulting to 'always', the corrector block runs and
          # a non-empty corrector makes the offense `:uncorrected` (correctable),
          # which stock reports as "[Correctable]" / counts as auto-correctable.
          # Skipping it would flip the offense to `:unsupported` and diverge from
          # stock's lint output. The bundle restricts the walk to candidate lines
          # (length > Max) on the Rust side — the sole lines that can become
          # offenses and consume a breakable range — which is identical to
          # computing it for all lines.
          install_breakables(Dispatch.offenses_for(processed_source, config, :line_length_breakables))

          candidates.each do |candidate|
            line_index, length, _line_start, _line_end, _indent_diff, heredoc_delimiters = candidate
            line = processed_source.lines[line_index]
            check_candidate(line, line_index, length, heredoc_delimiters)
          end
        end

        private

        def uri_regexp
          @uri_regexp ||= self.class.uri_regexp_for(cop_config)
        end

        # Install the per-line autocorrection data (breakable byte range and,
        # for `SplitStrings`, the string delimiter). Mirrors upstream's
        # `breakable_range_by_line_index` / `breakable_string_delimiters`.
        #
        # The range WIDTH must match stock: node claims span the chosen
        # element node's full `source_range` (stock stores
        # `breakable_node.source_range`), the rest are 1-byte ranges. The
        # inserted text is the same either way, but `Team#autocorrect` merges
        # every cop's corrector into one `TreeRewriter`, and whether another
        # cop's edit lands INSIDE the insertion's range (compatible child) or
        # CONTAINS it (clobbering) decides which cop survives the round — a
        # 1-byte range flips those merge outcomes and the `-a` trees drift.
        def install_breakables(breakables)
          buffer = processed_source.buffer
          off = SourceOffsets.for(processed_source.buffer.source)
          @breakable_range_by_line_index = {}
          @breakable_string_delimiters = {}
          @extra_string_breaks = {}
          breakables.each do |entry|
            line_index, insert_offset, end_offset, delimiter, extra_breaks = entry
            @breakable_range_by_line_index[line_index] =
              Parser::Source::Range.new(buffer, off[insert_offset], off[end_offset])
            @breakable_string_delimiters[line_index] = delimiter unless delimiter.empty?
            @extra_string_breaks[line_index] = extra_breaks unless extra_breaks.empty?
          end
        end

        def check_candidate(line, line_index, length, heredoc_delimiters)
          return if allowed_candidate?(line, line_index, heredoc_delimiters)

          # 1.89: a line that opens an endless method gets the multiline
          # rewrite (or brace-to-do/end conversion) instead of the breakable
          # correction. Same position as stock's `check_line` branch.
          if endless_methods_by_line.key?(line_index)
            return handle_endless_method_line(line, line_index)
          end

          if allow_rbs_inline_annotation? && rbs_inline_annotation_on_source_line?(line_index)
            return
          end

          if allow_cop_directives? && directive_on_source_line?(line_index)
            return check_directive_line(line, line_index)
          end

          if allow_uri? || allow_qualified_name?
            return check_line_for_exemptions(line, line_index)
          end

          register_offense(excess_range(nil, line, line_index), line, line_index, length: length)
        end

        def allowed_candidate?(line, line_index, heredoc_delimiters)
          matches_allowed_pattern?(line) ||
            shebang?(line, line_index) ||
            permitted_heredoc?(heredoc_delimiters)
        end

        def permitted_heredoc?(heredoc_delimiters)
          return false if heredoc_delimiters.empty?
          return false unless allowed_heredoc

          allowed_heredoc == true ||
            heredoc_delimiters.any? { |delimiter| allowed_heredoc.include?(delimiter) }
        end

        def shebang?(line, line_index)
          line_index.zero? && line.start_with?("#!")
        end

        def register_offense(loc, line, line_index, length: line_length(line))
          message = format(MSG, length: length, max: max)
          breakable_range = @breakable_range_by_line_index[line_index]

          add_offense(loc, message: message) do |corrector|
            self.max = line_length(line)

            insertion = if (delimiter = @breakable_string_delimiters[line_index])
                          [delimiter, " \\\n", delimiter].join
                        else
                          "\n"
                        end

            break_ranges(breakable_range, line_index).each do |range|
              corrector.insert_before(range, insertion)
            end
          end
        end

        # Stock 1.92 `break_ranges`: a string with a closing quote is broken
        # into every piece it needs in one pass. Rust computes the extra
        # break points (stock re-parses the rest of the string per piece).
        def break_ranges(breakable_range, line_index)
          return [] if breakable_range.nil?

          extra = @extra_string_breaks[line_index]
          return [breakable_range] unless extra

          buffer = processed_source.buffer
          off = SourceOffsets.for(processed_source.buffer.source)
          [breakable_range, *extra.map { |pos| Parser::Source::Range.new(buffer, off[pos], off[pos] + 1) }]
        end

        def excess_range(uri_range, line, line_index)
          excessive_position = if uri_range && uri_range.begin < max
                                 uri_range.end
                               else
                                 highlight_start(line)
                               end

          source_range(processed_source.buffer, line_index + 1,
                       excessive_position...(line_length(line)))
        end

        def highlight_start(line)
          [max - indentation_difference(line), 0].max
        end

        def check_directive_line(line, line_index)
          length_without_directive = line_length_without_directive(line)
          return if length_without_directive <= max

          range = max..(length_without_directive - 1)
          register_offense(
            source_range(processed_source.buffer, line_index + 1, range),
            line,
            line_index,
            length: length_without_directive
          )
        end

        def check_line_for_exemptions(line, line_index)
          uri_range            = range_if_applicable(line, :uri)
          qualified_name_range = range_if_applicable(line, :qualified_name)

          return if allowed_combination?(line, uri_range, qualified_name_range)

          range = uri_range || qualified_name_range
          register_offense(excess_range(range, line, line_index), line, line_index)
        end

        def range_if_applicable(line, type)
          return unless type == :uri ? allow_uri? : allow_qualified_name?

          find_excessive_range(line, type)
        end

        def allowed_combination?(line, uri_range, qualified_name_range)
          if uri_range && qualified_name_range
            allowed_position?(line, uri_range) && allowed_position?(line, qualified_name_range)
          elsif uri_range
            allowed_position?(line, uri_range)
          elsif qualified_name_range
            allowed_position?(line, qualified_name_range)
          else
            false
          end
        end

        # Memoized per instance: `max` is read several times per candidate line
        # (check_candidate / register_offense / excess_range / highlight_start)
        # and `cop_config` never changes within a run. The ExcludeLimit-generated
        # `max=` writer used in the corrector block appends to a tmp file for
        # `--auto-gen-config` aggregation and never feeds back into this reader.
        def max
          @max ||= cop_config["Max"]
        end
        alias max_line_length max

        def allowed_heredoc
          cop_config["AllowHeredoc"]
        end

        # Stock 1.89 tracks endless defs through `on_def` callbacks during
        # the Commissioner traversal; the wrapper has no per-node callbacks,
        # so the map is built lazily from the AST. Only a file with a
        # candidate line that survives the allowed checks ever pays the walk.
        def endless_methods_by_line
          @endless_methods_by_line ||= begin
            map = {}
            processed_source.ast&.each_node(:def, :defs) do |node|
              next unless node.endless?

              map[node.first_line - processed_source.buffer.first_line] = node
            end
            map
          end
        end

        # The endless-method handling below is verbatim from stock 1.89
        # (`correct_to_multiline` comes from the stock EndlessMethodRewriter
        # mixin, `indent` from Util).
        def handle_endless_method_line(line, line_index)
          if require_endless_methods?
            return register_required_endless_method_offense(line, line_index)
          end

          register_endless_method_offense(line, line_index)
        end

        def require_endless_methods?
          config.cop_enabled?("Style/EndlessMethod") &&
            config.for_cop("Style/EndlessMethod")["EnforcedStyle"] == "require_always"
        end

        def register_endless_method_offense(line, line_index)
          message = format(MSG, length: line_length(line), max: max)
          loc = excess_range(nil, line, line_index)
          node = endless_methods_by_line[line_index]

          add_offense(loc, message: message) do |corrector|
            self.max = line_length(line)

            correct_to_multiline(corrector, node) unless heredoc_body_after_method?(node)
          end
        end

        # 1.93 (rubocop#16322 / #16505), verbatim from stock: the correction
        # puts the body and `end` on lines of their own, which separates an
        # opener before the body, or on the last line, from its heredoc body.
        def heredoc_body_after_method?(node)
          body_begin = node.body.source_range.begin_pos

          heredoc_openers.any? do |opener|
            (opener.line == node.first_line && opener.begin_pos < body_begin) ||
              (opener.line == node.last_line && opener.begin_pos < node.source_range.end_pos)
          end
        end

        def heredoc_openers
          ast = processed_source.ast
          return [] if ast.nil?

          @heredoc_openers ||= ast.each_node(:any_str).select(&:heredoc?).map(&:source_range)
        end

        def register_required_endless_method_offense(line, line_index)
          node = endless_methods_by_line[line_index]
          loc = excess_range(nil, line, line_index)

          add_offense(loc, message: format(MSG, length: line_length(line), max: max)) do |corrector|
            self.max = line_length(line)

            if correctable_endless_method_block?(node)
              correct_endless_method_block_to_multiline(corrector, node)
            end
          end
        end

        def correctable_endless_method_block?(node)
          block_node = node.body

          block_node&.type?(:any_block) &&
            block_node.braces? &&
            block_node.single_line? &&
            block_node.body &&
            !receiver_contains_heredoc?(block_node)
        end

        def correct_endless_method_block_to_multiline(corrector, node)
          block_node = node.body
          block_arguments = block_node.arguments? ? " #{block_node.arguments.source}" : ""
          replacement = [
            "#{block_node.send_node.source} do#{block_arguments}",
            "#{indent(node, offset: 2)}#{block_node.body.source}",
            "#{indent(node)}end"
          ].join("\n")

          corrector.replace(block_node, replacement)
        end

        def receiver_contains_heredoc?(node)
          return false unless (receiver = node.receiver)
          return true if receiver.any_str_type? && receiver.heredoc?

          receiver.each_descendant(:any_str).any?(&:heredoc?)
        end
      end
    end
  end
end
