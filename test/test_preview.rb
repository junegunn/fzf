# frozen_string_literal: true

require_relative 'lib/common'

# Test cases for preview
class TestPreview < TestInteractive
  def test_preview2_split_and_environment
    assert tmux.resize(width: 80, height: 24)
    tmux.send_keys "seq 5 | #{FZF} --preview 'echo A-$FZF_PREVIEW_LINES-$FZF_PREVIEW_COLUMNS-{}' " \
                   "--preview2 'echo B-$LINES-$COLUMNS-$FZF_PREVIEW_TOP-$FZF_PREVIEW_LEFT-{}' --preview2-window 30% " \
                   "--bind 'd:change-preview-window(down)+refresh-preview+refresh-preview2,p:transform-prompt(echo $FZF_PREVIEW_COLUMNS/$FZF_PREVIEW2_COLUMNS)'", :Enter
    tmux.until do |lines|
      assert_includes lines[1], 'A-15-36-1'
      assert_includes lines[18], 'B-5-36-18-42-1'
    end
    tmux.send_keys :d
    tmux.until do |lines|
      assert_includes lines[13], 'A-10-52-1'
      assert_includes lines[13], 'B-10-20-13-58-1'
    end
    tmux.send_keys :p
    tmux.until { |lines| assert lines.any_include?('52/20') }
  end

  def test_preview2_command_environment
    assert tmux.resize(width: 80, height: 24)
    command = 'echo $FZF_PREVIEW_LABEL/${FZF_PREVIEW_LINES-unset}/${FZF_PREVIEW2_LABEL-unset}/${FZF_PREVIEW2_LINES-unset}'
    tmux.send_keys "seq 5 | FZF_PREVIEW_LINES=88 FZF_PREVIEW2_LABEL=outer FZF_PREVIEW2_LINES=99 #{FZF} " \
                   "--preview '#{command}' --preview-label A --preview2 '#{command}' --preview2-label B --preview2-window 30% " \
                   "--bind 's:hide-preview2+transform-prompt(#{command}),h:hide-preview+transform-prompt(#{command})'", :Enter
    tmux.until do |lines|
      assert_includes lines[1], 'A/15/unset/unset'
      assert_includes lines[18], 'B/5/unset/unset'
    end
    tmux.send_keys :s
    tmux.until { |lines| assert lines.any_include?('A/22/B/unset') }
    tmux.send_keys :h
    tmux.until { |lines| assert lines.any_include?('A/unset/B/unset') }
  end

  def test_preview2_follows_primary_layout
    assert tmux.resize(width: 80, height: 24)
    tmux.send_keys "seq 5 | #{FZF} --preview 'echo FIRST' --preview2 'echo SECOND' --preview-window 'right,50%,<35(down,50%)'", :Enter
    tmux.until { |lines| assert_equal 42, lines[13]&.index('SECOND') }
    assert tmux.resize(width: 60)
    tmux.until do |lines|
      assert_equal 2, lines[13]&.index('FIRST')
      assert_equal 32, lines[13]&.index('SECOND')
    end
    assert tmux.resize(width: 80, height: 5)
    tmux.until do |lines|
      assert_equal 42, lines[1]&.index('FIRST')
      refute lines.any_include?('SECOND')
    end
    assert tmux.resize(height: 24)
    tmux.until { |lines| assert_equal 42, lines[13]&.index('SECOND') }
  end

  def test_preview2_line_borders
    assert tmux.resize(width: 80, height: 24)
    tmux.send_keys "seq 5 | #{FZF} --style minimal --preview 'echo FIRST' --preview2 'echo SECOND' " \
                   "--bind 'space:change-preview-window(down|left|up)'", :Enter
    divider = '─' * 39
    side_by_side = 'FIRST'.ljust(40) + '│ SECOND'
    tmux.until do |lines|
      assert_equal '│ FIRST', lines[0]&.slice(40..)
      assert_equal "├#{divider}", lines[12]&.slice(40..)
      assert_equal '│ SECOND', lines[13]&.slice(40..)
    end
    tmux.send_keys :Space
    tmux.until do |lines|
      assert_equal "─#{divider}┬#{divider}", lines[12]
      assert_equal side_by_side, lines[13]
    end
    tmux.send_keys :Space
    tmux.until do |lines|
      assert_equal "#{divider}┤", lines[12]&.slice(0, 40)
      assert_equal '│', lines[13]&.slice(39)
    end
    tmux.send_keys :Space
    tmux.until do |lines|
      assert_equal "─#{divider}┴#{divider}", lines[11]
      assert_equal side_by_side, lines[0]
    end
  end

  def test_preview2_line_border_label_and_scrollbar
    assert tmux.resize(width: 80, height: 24)
    tmux.send_keys "seq 5 | #{FZF} --preview 'echo FIRST' --preview2 'seq 100' --preview-border line --preview2-border line " \
                   "--preview-window up --preview2-label INITIAL --scrollbar '#' " \
                   "--bind 'space:change-preview-window(down)+change-preview2-label(UPDATED)'", :Enter
    tmux.until do |lines|
      assert_includes lines[11].to_s, 'INITIAL'
      assert_equal '┴', lines[11][40]
      assert_equal '#', lines[0][79]
    end
    tmux.send_keys :Space
    tmux.until do |lines|
      assert_includes lines[12].to_s, 'UPDATED'
      assert_equal '┬', lines[12][40]
      assert_equal '─', lines[12][79]
      assert_equal '#', lines[13]&.slice(79)
    end
  end

  def test_preview2_left_mixed_borders
    assert tmux.resize(width: 80, height: 24)
    tmux.send_keys "seq 5 | #{FZF} --preview 'echo FIRST' --preview-window left,50%,border-none " \
                   "--preview2 'echo SECOND' --preview2-border double --color list-bg:green,preview2-bg:red --bind 't:toggle-preview2'", :Enter
    check_border = lambda do
      tmux.until do |lines|
        assert_includes lines[13], 'SECOND'
        assert_equal '╗', lines[12][39]
        assert_equal '║', lines[13][39]
        assert_equal '╝', lines[23][39]
        assert_equal [[0, 39, 'red'], [40, 79, 'green']], tmux.bg_ranges[13]
      end
    end
    check_border.call
    tmux.send_keys :t
    tmux.until do |lines|
      refute lines.any_include?('SECOND')
      refute lines.any_include?('║')
    end
    tmux.send_keys :t
    check_border.call
  end

  def test_preview2_resize_binding
    assert tmux.resize(width: 80, height: 24)
    tmux.send_keys "seq 5 | #{FZF} --preview 'echo A-$FZF_PREVIEW_COLUMNS' --preview2 'echo B-$FZF_PREVIEW_COLUMNS' " \
                   "--preview-window 'right,50%,<35(down,50%)' --preview2-window 30% " \
                   "--bind 'resize:refresh-preview+refresh-preview2+transform-prompt(echo $FZF_COLUMNS/$FZF_PREVIEW_COLUMNS/$FZF_PREVIEW2_COLUMNS)'", :Enter
    tmux.until do |lines|
      assert_includes lines[1], 'A-36'
      assert_includes lines[18], 'B-36'
    end
    assert tmux.resize(width: 60)
    tmux.until do |lines|
      assert_includes lines[13], 'A-38'
      assert_includes lines[13], 'B-14'
      assert lines.any_include?('60/38/14')
    end
  end

  def test_preview2_resize_during_execute
    assert tmux.resize(width: 80, height: 5)
    tmux.send_keys "seq 5 | #{FZF} --sync --preview 'echo FIRST-{}' --preview2 'echo SECOND-{}' " \
                   "--bind 'x:execute(echo PAUSED; cat #{FIFONAME} >/dev/null)'", :Enter
    tmux.until do |lines|
      assert_includes lines[1], 'FIRST-1'
      refute lines.any_include?('SECOND')
    end
    tmux.send_keys :x
    tmux.until { |lines| assert lines.any_include?('PAUSED') }
    assert tmux.resize(height: 24)
    File.write(FIFONAME, 'resume')
    tmux.until { |lines| assert_includes lines[13], 'SECOND-1' }
  end

  def test_preview_resize_during_execute
    assert tmux.resize(width: 60, height: 24)
    tmux.send_keys "seq 5 | #{FZF} --sync --preview 'echo FIRST-{}' --preview-window 'right,50%,<33(hidden)' " \
                   "--bind 'x:execute(echo PAUSED; cat #{FIFONAME} >/dev/null)'", :Enter
    tmux.until do |lines|
      assert_equal 5, lines.match_count
      refute lines.any_include?('FIRST')
    end
    tmux.send_keys :x
    tmux.until { |lines| assert lines.any_include?('PAUSED') }
    assert tmux.resize(width: 90)
    File.write(FIFONAME, 'resume')
    tmux.until { |lines| assert_includes lines[1], 'FIRST-1' }
  end

  def test_preview2_visibility
    tmux.send_keys "seq 5 | #{FZF} --preview 'echo A-{}' --preview2 'echo B-{}' --preview2-window hidden " \
                   "--bind 'p:toggle-preview,s:show-preview2,h:hide-preview2,t:toggle-preview2'", :Enter
    tmux.until do |lines|
      assert lines.any_include?('A-1')
      refute lines.any_include?('B-1')
    end
    tmux.send_keys :s
    tmux.until { |lines| assert lines.any_include?('B-1') }
    tmux.send_keys :p, :h, :Up
    tmux.until do |lines|
      assert_includes lines, '> 2'
      refute lines.any_include?('A-')
      refute lines.any_include?('B-')
    end
    tmux.send_keys :p
    tmux.until do |lines|
      assert lines.any_include?('A-2')
      refute lines.any_include?('B-')
    end
    tmux.send_keys :t
    tmux.until { |lines| assert lines.any_include?('B-2') }
    tmux.send_keys :p, :Up, :p
    tmux.until do |lines|
      assert lines.any_include?('A-3')
      assert lines.any_include?('B-3')
    end
  end

  def test_preview2_action_without_secondary_command
    tmux.send_keys "seq 5 | #{FZF} --preview 'echo FIRST-{}' " \
                   "--bind 'x:toggle-preview2+transform-prompt(echo $FZF_ACTION/{fzf:action})'", :Enter
    tmux.until { |lines| assert lines.any_include?('FIRST-1') }
    tmux.send_keys :x
    tmux.until { |lines| assert lines.any_include?('toggle-preview2/toggle-preview2') }
  end

  def test_preview2_requires_primary_window
    tmux.send_keys "seq 5 | #{FZF} --preview2 'echo B-{} | tee -a #{tempname}' " \
                   "--bind 's:show-preview2+preview2(echo ONCE),a:change-preview(echo A-{}),x:change-preview()'", :Enter
    tmux.until { |lines| assert_equal 5, lines.match_count }
    tmux.send_keys :s, :Up
    tmux.until { |lines| assert_includes lines, '> 2' }
    refute_path_exists tempname
    tmux.send_keys :a
    tmux.until do |lines|
      assert lines.any_include?('A-2')
      assert lines.any_include?('B-2')
    end
    tmux.send_keys :x, :Up
    tmux.until { |lines| assert_includes lines, '> 3' }
    assert_equal %w[B-2], File.readlines(tempname, chomp: true)
  end

  def test_preview2_long_label
    assert tmux.resize(width: 80, height: 24)
    tmux.send_keys "seq 5 | #{FZF} --preview 'echo FIRST' --preview-window down --preview-label PRIMARY " \
                   "--preview2 'echo SECOND' --preview2-window 10 --preview2-label #{'x' * 50} --preview2-label-pos 2", :Enter
    tmux.until do |lines|
      assert_includes lines[13], 'SECOND'
      assert_includes lines[12], 'PRIMARY'
      assert_equal 66, lines[12].index('x')
      assert lines[12].end_with?('··')
    end
  end

  def test_preview2_label_with_only_top_border
    assert tmux.resize(width: 80, height: 24)
    tmux.send_keys "seq 5 | #{FZF} --preview 'echo FIRST' --preview2 'seq 11' --preview2-border line " \
                   "--preview2-label INITIAL --preview2-label-pos bottom --bind 'x:change-preview2-label(UPDATED)'", :Enter
    tmux.until do |lines|
      assert_includes lines[12], 'INITIAL'
      assert lines[23].end_with?('11')
    end
    tmux.send_keys :x
    tmux.until do |lines|
      assert_includes lines[12], 'UPDATED'
      assert lines[23].end_with?('11')
    end
  end

  def test_preview2_command_and_label
    assert tmux.resize(width: 80, height: 24)
    tmux.send_keys "seq 5 | #{FZF} --preview 'echo A-{} >> #{tempname}; echo FIRST' --preview-label Alpha " \
                   "--preview2 'echo B-{}' --preview2-label Beta " \
                   "--bind 'p:preview2(echo ONCE),r:refresh-preview2,c:change-preview2(echo NEW-{})+transform-preview2-label(echo Label-{}),w:change-preview2-window(25%|50%)'", :Enter
    tmux.until do |lines|
      assert_includes lines[1], 'FIRST'
      assert_includes lines[12], 'Beta'
      assert_includes lines[13], 'B-1'
    end
    tmux.send_keys :p
    tmux.until { |lines| assert_includes lines[13], 'ONCE' }
    tmux.send_keys :r
    tmux.until { |lines| assert_includes lines[13], 'B-1' }
    tmux.send_keys :c, :w
    tmux.until do |lines|
      assert_includes lines[0], 'Alpha'
      assert_includes lines[18], 'Label-1'
      assert_includes lines[19], 'NEW-1'
    end
    tmux.send_keys :w
    tmux.until { |lines| assert_includes lines[13], 'NEW-1' }
    assert_equal %w[A-1], File.readlines(tempname, chomp: true)
  end

  def test_preview2_one_off
    assert tmux.resize(width: 80, height: 24)
    tmux.send_keys "seq 5 | #{FZF} --preview 'seq 100' --bind 'p:preview2(echo ONCE),t:toggle-preview,s:toggle-preview2'", :Enter
    tmux.until { |lines| assert_includes lines[20], ' 20 ' }
    tmux.send_keys :p
    tmux.until { |lines| assert_includes lines[13], 'ONCE' }
    tmux.send_keys :s
    tmux.until { |lines| assert_includes lines[20], ' 20 ' }
    tmux.send_keys :p
    tmux.until { |lines| assert_includes lines[13], 'ONCE' }
    tmux.send_keys :t, :Up, :t
    tmux.until { |lines| assert_includes lines[20], ' 20 ' }
  end

  def test_preview2_one_off_dimensions
    assert tmux.resize(width: 80, height: 24)
    command = 'echo size=$FZF_PREVIEW_LINES/$FZF_PREVIEW_COLUMNS'
    tmux.send_keys "seq 5 | #{FZF} --bind 'x:preview(#{command})+preview2(#{command}),h:hide-preview,d:change-preview-window(down)'", :Enter
    tmux.until { |lines| assert_equal 5, lines.match_count }
    tmux.send_keys :x
    tmux.until do |lines|
      assert_includes lines[1], 'size=10/36'
      assert_includes lines[13], 'size=10/36'
    end
    tmux.send_keys :h, :d, :x
    tmux.until { |lines| assert_equal 2, lines[13].to_s.scan('size=10/36').length }
  end

  def test_preview2_zero_size
    assert tmux.resize(width: 80, height: 24)
    tmux.send_keys "seq 5 | #{FZF} --sync --preview 'seq 100' --preview2 'echo B-{} | tee -a #{tempname}' " \
                   "--preview2-window 0 --bind 'w:change-preview2-window(50%|0),t:toggle-preview2'", :Enter
    wait { assert_path_exists tempname }
    tmux.until { |lines| assert_includes lines[20], ' 20 ' }
    tmux.send_keys :w
    tmux.until { |lines| assert_includes lines[13], 'B-1' }
    tmux.send_keys :w, :t, :Up
    tmux.until { |lines| assert lines.any_include?('> 2') }
    tmux.send_keys :t
    wait { assert_equal %w[B-1 B-2], File.readlines(tempname, chomp: true) }
  end

  def test_preview2_zero_primary
    tmux.send_keys "seq 5 | #{FZF} --sync --preview 'echo A-{} | tee -a #{tempname}' --preview-window 0 " \
                   "--preview2 'echo B-{} | tee -a #{tempname}' --bind 'w:change-preview-window(50%|0),s:show-preview2'", :Enter
    wait { assert_path_exists tempname }
    tmux.send_keys :s, :Up
    wait { assert_equal %w[A-1 A-2], File.readlines(tempname, chomp: true) }
    tmux.send_keys :w
    tmux.until do |lines|
      assert lines.any_include?('A-2')
      assert lines.any_include?('B-2')
    end
    tmux.send_keys :w, :Up
    wait { assert_equal %w[A-1 A-2 B-2 A-3], File.readlines(tempname, chomp: true) }
  end

  def test_preview2_dynamic_command
    assert tmux.resize(width: 80, height: 24)
    tmux.send_keys "seq 5 | #{FZF} --preview 'seq 100' --preview2-window 3 --preview2-border double " \
                   "--bind 'b:change-preview2(echo B-{}),l:bg-transform-preview2-label(echo LABEL-{}),x:change-preview2()'", :Enter
    tmux.until { |lines| assert_includes lines[20], ' 20 ' }
    tmux.send_keys :b, :l
    tmux.until do |lines|
      assert_includes lines[19], 'LABEL-1'
      assert_includes lines[20], '║ B-1'
    end
    tmux.send_keys :x
    tmux.until { |lines| assert_includes lines[20], ' 20 ' }
  end

  def test_preview2_label_large_output
    tmux.send_keys "seq 5 | #{FZF} --preview 'echo FIRST' --preview2 'echo SECOND-{}' " \
                   "--bind 'x:transform-preview2-label(echo SYNC; seq 100000 && echo done >> #{tempname})," \
                   "y:bg-transform-preview2-label(echo ASYNC; seq 100000 && echo done >> #{tempname})'", :Enter
    tmux.until { |lines| assert lines.any_include?('SECOND-1') }
    tmux.send_keys :x
    tmux.until { |lines| assert lines.any_include?('SYNC') }
    tmux.send_keys :y
    tmux.until { |lines| assert lines.any_include?('ASYNC') }
    assert_equal %w[done done], File.readlines(tempname, chomp: true)
  end

  def test_preview2_queued_label_files
    # Three can run immediately. Queue one more with a different item.
    action = "bg-transform-preview2-label(sleep 0.2; cat {f} >> #{tempname}; echo ITEM-{})"
    tmux.send_keys "seq 5 | #{FZF} --sync --preview 'echo FIRST' --preview2 'echo SECOND-{}' " \
                   "--bind 'x:#{Array.new(4, action).join('+up+')}'", :Enter
    tmux.until { |lines| assert lines.any_include?('SECOND-1') }
    tmux.send_keys :x
    wait do
      assert_path_exists tempname
      assert_equal %w[1 2 3 4], File.readlines(tempname, chomp: true).sort
    end
  end

  def test_preview2_queued_label_cancel
    Dir.mktmpdir do |dir|
      action = "bg-transform-preview2-label(cat {f} >> #{tempname}; sleep 10)"
      tmux.send_keys "seq 5 | TMPDIR=#{dir.shellescape} #{FZF} --sync --preview 'echo FIRST' --preview2 'echo SECOND-{}' " \
                     "--bind 'x:#{Array.new(4, action).join('+up+')},c:bg-cancel+bg-transform-preview2-label(echo AFTER)'", :Enter
      tmux.until { |lines| assert lines.any_include?('SECOND-1') }
      tmux.send_keys :x
      wait do
        assert_path_exists tempname
        assert_equal %w[1 2 3], File.readlines(tempname, chomp: true).sort
      end
      tmux.send_keys :c
      tmux.until { |lines| assert lines.any_include?('AFTER') }
      wait { assert_empty Dir.glob(File.join(dir, 'fzf-temp-*')) }
      assert_equal %w[1 2 3], File.readlines(tempname, chomp: true).sort
    end
  end

  def test_preview2_wrap_and_follow
    assert tmux.resize(width: 80, height: 24)
    text = ('x' * 36) + 'END'
    tmux.send_keys "seq 5 | #{FZF} --preview 'echo #{text}' --preview2 'seq 20; echo #{text}' " \
                   "--preview2-window follow --preview2-wrap-sign ZZ --bind 'w:toggle-preview2-wrap,h:hide-preview2'", :Enter
    tmux.until { |lines| assert_includes lines[21], ' 20 ' }
    tmux.send_keys :w
    tmux.until do |lines|
      assert_includes lines[1], 'x' * 36
      refute_includes lines[2], 'END'
      assert_includes lines[20], ' 20 '
      assert_includes lines[22], 'ZZEND'
    end
    tmux.send_keys :h
    tmux.until { |lines| refute lines.any_include?('END') }
  end

  def test_preview2_disable_follow_while_shrinking
    assert tmux.resize(width: 80, height: 24)
    tmux.send_keys "seq 5 | #{FZF} --preview 'echo FIRST' --preview2 'seq 100' --preview2-window follow " \
                   "--bind 'n:change-preview2-window(25%,nofollow),f:change-preview2-window(25%,follow)'", :Enter
    tmux.until { |lines| assert_includes lines[13], ' 91/100 ' }
    # Apply nofollow before resizing so the first visible line stays put.
    tmux.send_keys :n
    tmux.until { |lines| assert_includes lines[19], ' 91/100 ' }
    tmux.send_keys :f
    tmux.until { |lines| assert_includes lines[19], ' 97/100 ' }
  end

  def test_preview2_cancel_before_activation
    # With --sync, the preview workers start after the start binding.
    # Use transform so the hide action runs after the one-off preview.
    tmux.send_keys "seq 5 | #{FZF} --sync --preview 'echo FIRST' --preview2 'echo LIVE | tee -a #{tempname}' " \
                   "--bind 'start:preview2(echo CANCELED >> #{tempname})+transform(echo hide-preview2),s:show-preview2'", :Enter
    tmux.until { |lines| assert_equal 5, lines.match_count }
    tmux.send_keys :s
    tmux.until { |lines| assert lines.any_include?('LIVE') }
    assert_equal %w[LIVE], File.readlines(tempname, chomp: true)
  end

  def test_preview2_late_output_after_hide
    preview = "echo {} >> #{tempname}; if [ {} = 1 ]; then sleep 0.35; echo OLD; else cat #{FIFONAME}; fi"
    tmux.send_keys "seq 5 | #{FZF} --sync --preview 'echo A-{}' --preview2 '#{preview}' --bind 't:toggle-preview2'", :Enter
    wait { assert_path_exists tempname }
    tmux.send_keys :t, :Up, :t
    # The first command may finish during the cancellation grace period.
    # The second one starts after it finishes and waits for our input.
    wait { assert_equal %w[1 2], File.readlines(tempname, chomp: true) }
    tmux.until do |lines|
      assert lines.any_include?('A-2')
      refute lines.any_include?('OLD')
    end
    File.write(FIFONAME, 'NEW')
    tmux.until { |lines| assert lines.any_include?('NEW') }
  end

  def test_preview2_streaming
    tmux.send_keys "seq 5 | #{FZF} --sync --preview 'echo FIRST-{}; cat #{FIFONAME}' --preview2 'echo SECOND-{}'", :Enter
    tmux.until do |lines|
      assert lines.any_include?('FIRST-1')
      assert lines.any_include?('SECOND-1')
    end
    tmux.send_keys :Up
    tmux.until do |lines|
      assert lines.any_include?('FIRST-2')
      assert lines.any_include?('SECOND-2')
    end
    File.write(FIFONAME, 'END')
    tmux.until { |lines| assert lines.any_include?('END') }
  end

  def test_preview2_wait
    tmux.send_keys "seq 5 | #{FZF} --sync --preview 'echo A-{q}-{}' --preview2 'echo B-{q}-{*}' " \
                   "--bind 'a:change-query(3)+wait+refresh-preview+refresh-preview2'", :Enter
    tmux.until { |lines| assert lines.any_include?('B--1 2 3 4 5') }
    tmux.send_keys :a
    tmux.until do |lines|
      assert lines.any_include?('A-3-3')
      assert lines.any_include?('B-3-3')
    end
  end

  def test_preview2_scroll
    assert tmux.resize(width: 80, height: 24)
    tmux.send_keys "seq 5 | #{FZF} --preview 'seq 100' --preview2 'seq 100' --preview2-window '+14,~1' " \
                   "--bind 'a:preview-down,b:preview2-down,c:preview2-bottom,t:preview2-top'", :Enter
    tmux.until { |lines| assert_includes lines[13], ' 14/100 ' }
    tmux.send_keys :b
    tmux.until do |lines|
      assert_includes lines[1], ' 1/100 '
      assert_includes lines[13], ' 15/100 '
      assert_includes lines[14], ' 15 '
    end
    tmux.send_keys :a, :c
    tmux.until do |lines|
      assert_includes lines[1], ' 2/100 '
      assert_includes lines[22], ' 100 '
    end
    tmux.send_keys :t
    tmux.until { |lines| assert_includes lines[14], ' 2 ' }
  end

  def test_preview2_scrollbar
    assert tmux.resize(width: 80, height: 24)
    [%w[L L L], %w[LP P P], %w[LP┃ P ┃]].each do |chars, primary, secondary|
      tmux.send_keys "seq 100 | #{FZF} --scrollbar=#{chars} --preview 'seq 100' --preview2 'seq 100'", :Enter
      tmux.until do |lines|
        assert_equal 100, lines.match_count
        assert_includes lines[21], 'L'
        assert_equal primary, lines[1][78]
        assert_equal secondary, lines[13][78]
      end
      tmux.send_keys :Enter
      tmux.until { |lines| assert_equal '1', lines.last }
    end
  end

  def test_preview2_mouse
    assert tmux.resize(width: 80, height: 24)
    tmux.send_keys "seq 5 | #{FZF} --preview 'seq 100' --preview2 'seq 100' --scrollbar '|' --bind 'preview2-scroll-down:preview2-page-down'", :Enter
    tmux.until { |lines| assert_includes lines[13], ' 1/100' }
    tmux.send_mouse("\e[<65;56;16M")
    tmux.until do |lines|
      assert_includes lines[1], ' 1/100'
      assert_includes lines[13], ' 11/100'
    end
    tmux.drag(55, 19, 55, 17)
    tmux.until { |lines| assert_includes lines[13], ' 13/100' }
    tmux.click(79, 23)
    tmux.until do |lines|
      assert_includes lines[1], ' 1/100'
      assert_includes lines[22], ' 100 '
    end
  end

  def test_preview2_drag_dividers
    assert tmux.resize(width: 80, height: 24)
    tmux.send_keys "seq 5 | #{FZF} --preview 'echo FIRST' --preview2 'echo SECOND' --bind 'd:change-preview-window(down)'", :Enter
    tmux.until { |lines| assert_equal 42, lines[13]&.index('SECOND') }
    tmux.drag(60, 13, 60, 17)
    tmux.until { |lines| assert_equal 42, lines[17]&.index('SECOND') }
    tmux.drag(41, 19, 47, 19)
    tmux.until do |lines|
      assert_equal 48, lines[1]&.index('FIRST')
      assert_equal 48, lines[17]&.index('SECOND')
    end
    tmux.send_keys :d
    tmux.until { |lines| assert_equal 42, lines[13]&.index('SECOND') }
    tmux.drag(41, 18, 51, 18)
    tmux.until do |lines|
      assert_equal 2, lines[13]&.index('FIRST')
      assert_equal 52, lines[13]&.index('SECOND')
    end
  end

  def test_preview
    tmux.send_keys %(seq 1000 | sed s/^2$// | #{FZF} -m --preview 'sleep 0.2; echo {{}-{+}}' --bind ?:toggle-preview), :Enter
    tmux.until { |lines| assert_includes lines[1], ' {1-1} ' }
    tmux.send_keys :Up
    tmux.until { |lines| assert_includes lines[1], ' {-} ' }
    tmux.send_keys '555'
    tmux.until { |lines| assert_includes lines[1], ' {555-555} ' }
    tmux.send_keys '?'
    tmux.until { |lines| refute_includes lines[1], ' {555-555} ' }
    tmux.send_keys '?'
    tmux.until { |lines| assert_includes lines[1], ' {555-555} ' }
    tmux.send_keys :BSpace
    tmux.until { |lines| assert lines[-2]&.start_with?('  28/1000 ') }
    tmux.send_keys 'foobar'
    tmux.until { |lines| refute_includes lines[1], ' {55-55} ' }
    tmux.send_keys 'C-u'
    tmux.until { |lines| assert_equal 1000, lines.match_count }
    tmux.until { |lines| assert_includes lines[1], ' {1-1} ' }
    tmux.send_keys :BTab
    tmux.until { |lines| assert_includes lines[1], ' {-1} ' }
    tmux.send_keys :BTab
    tmux.until { |lines| assert_includes lines[1], ' {3-1 } ' }
    tmux.send_keys :BTab
    tmux.until { |lines| assert_includes lines[1], ' {4-1  3} ' }
    tmux.send_keys :BTab
    tmux.until { |lines| assert_includes lines[1], ' {5-1  3 4} ' }
  end

  def test_toggle_preview_without_default_preview_command
    tmux.send_keys %(seq 100 | #{FZF} --bind 'space:preview(echo [{}]),enter:toggle-preview' --preview-window up,border-double), :Enter
    tmux.until do |lines|
      assert_equal 100, lines.match_count
      refute_includes lines[1], '║ [1]'
    end

    # toggle-preview should do nothing
    tmux.send_keys :Enter
    tmux.until { |lines| refute_includes lines[1], '║ [1]' }
    tmux.send_keys :Up
    tmux.until do |lines|
      refute_includes lines[1], '║ [1]'
      refute_includes lines[1], '║ [2]'
    end

    tmux.send_keys :Up
    tmux.until do |lines|
      assert_includes lines, '> 3'
      refute_includes lines[1], '║ [3]'
    end

    # One-off preview action
    tmux.send_keys :Space
    tmux.until { |lines| assert_includes lines[1], '║ [3]' }

    # toggle-preview to hide it
    tmux.send_keys :Enter
    tmux.until { |lines| refute_includes lines[1], '║ [3]' }

    # toggle-preview again does nothing
    tmux.send_keys :Enter, :Up
    tmux.until do |lines|
      assert_includes lines, '> 4'
      refute_includes lines[1], '║ [4]'
    end
  end

  def test_show_and_hide_preview
    tmux.send_keys %(seq 100 | #{FZF} --preview-window hidden,border-bold --preview 'echo [{}]' --bind 'a:show-preview,b:hide-preview'), :Enter

    # Hidden by default
    tmux.until do |lines|
      assert_equal 100, lines.match_count
      refute_includes lines[1], '┃ [1]'
    end

    # Show
    tmux.send_keys :a
    tmux.until { |lines| assert_includes lines[1], '┃ [1]' }

    # Already shown
    tmux.send_keys :a
    tmux.send_keys :Up
    tmux.until { |lines| assert_includes lines[1], '┃ [2]' }

    # Hide
    tmux.send_keys :b
    tmux.send_keys :Up
    tmux.until do |lines|
      assert_includes lines, '> 3'
      refute_includes lines[1], '┃ [3]'
    end

    # Already hidden
    tmux.send_keys :b
    tmux.send_keys :Up
    tmux.until do |lines|
      assert_includes lines, '> 4'
      refute_includes lines[1], '┃ [4]'
    end

    # Show it again
    tmux.send_keys :a
    tmux.until { |lines| assert_includes lines[1], '┃ [4]' }
  end

  def test_preview_hidden
    tmux.send_keys %(seq 1000 | #{FZF} --preview 'echo {{}-{}-$FZF_PREVIEW_LINES-$FZF_PREVIEW_COLUMNS}' --preview-window down:1:hidden --bind ?:toggle-preview), :Enter
    tmux.until { |lines| assert_equal '>', lines[-1] }
    tmux.send_keys '?'
    tmux.until { |lines| assert_match(/ {1-1-1-[0-9]+}/, lines[-2]) }
    tmux.send_keys '555'
    tmux.until { |lines| assert_match(/ {555-555-1-[0-9]+}/, lines[-2]) }
    tmux.send_keys '?'
    tmux.until { |lines| assert_equal '> 555', lines[-1] }
  end

  def test_preview_size_0
    tmux.send_keys %(seq 100 | #{FZF} --reverse --preview 'echo {} >> #{tempname}; echo ' --preview-window 0 --bind space:toggle-preview), :Enter
    tmux.until do |lines|
      assert_equal 100, lines.match_count
      assert_equal '  100/100', lines[1]
      assert_equal '> 1', lines[2]
    end
    wait do
      assert_path_exists tempname
      assert_equal %w[1], File.readlines(tempname, chomp: true)
    end
    tmux.send_keys :Space, :Down, :Down
    tmux.until { |lines| assert_equal '> 3', lines[4] }
    wait do
      assert_path_exists tempname
      assert_equal %w[1], File.readlines(tempname, chomp: true)
    end
    tmux.send_keys :Space, :Down
    tmux.until { |lines| assert_equal '> 4', lines[5] }
    wait do
      assert_path_exists tempname
      assert_equal %w[1 3 4], File.readlines(tempname, chomp: true)
    end
  end

  def test_show_and_hide_preview_size_0
    FileUtils.touch(tempname)
    tmux.send_keys "seq 4 | #{FZF} --sync --preview-window 0 --preview 'echo {} >> #{tempname}' " \
                   "--bind 's:show-preview,h:hide-preview'", :Enter
    wait { assert_equal %w[1], File.readlines(tempname, chomp: true) }

    # The background preview is already active. Showing it again is a no-op.
    tmux.send_keys :s, :Up
    wait { assert_equal %w[1 2], File.readlines(tempname, chomp: true) }

    tmux.send_keys :h, :Up
    tmux.until { assert_includes it, '> 3' }
    tmux.send_keys :h, :Up
    tmux.until { assert_includes it, '> 4' }
    tmux.send_keys :s
    wait { assert_equal %w[1 2 4], File.readlines(tempname, chomp: true) }
  end

  def test_preview_size_0_without_default_command
    FileUtils.touch(tempname)
    tmux.send_keys "seq 3 | #{FZF} --sync --preview-window 0 " \
                   "--bind 't:toggle-preview,h:hide-preview,s:show-preview,c:change-preview(echo {} >> #{tempname})'", :Enter
    tmux.until { |lines| assert_equal 3, lines.match_count }

    # With no preview to control, leave the initial visibility unchanged.
    tmux.send_keys :t, :h, :s, :c
    wait { assert_equal %w[1], File.readlines(tempname, chomp: true) }
    tmux.send_keys :Up
    wait { assert_equal %w[1 2], File.readlines(tempname, chomp: true) }
  end

  def test_toggle_zero_sized_one_off_preview
    tmux.send_keys "seq 3 | #{FZF} --preview-window 0 " \
                   "--bind 'p:preview(echo ONCE; touch #{tempname}),t:toggle-preview,r:change-preview-window(50%)+change-prompt(READY)'", :Enter
    tmux.until { |lines| assert_equal 3, lines.match_count }
    tmux.send_keys :p
    wait { assert_path_exists tempname }

    # The first toggle dismisses the preview. The second has no command to run.
    tmux.send_keys :t, :t, :r
    tmux.until do |lines|
      assert_equal 'READY', lines.last
      refute lines.any_include?('ONCE')
    end
  end

  def test_preview_size_0_hidden
    tmux.send_keys %(seq 100 | #{FZF} --reverse --preview 'echo {} >> #{tempname}; echo ' --preview-window 0,hidden --bind space:toggle-preview), :Enter
    tmux.until { |lines| assert_equal 100, lines.match_count }
    tmux.send_keys :Down, :Down
    tmux.until { |lines| assert_includes lines, '> 3' }
    wait { refute_path_exists tempname }
    tmux.send_keys :Space
    wait do
      assert_path_exists tempname
      assert_equal %w[3], File.readlines(tempname, chomp: true)
    end
    tmux.send_keys :Down
    wait do
      assert_equal %w[3 4], File.readlines(tempname, chomp: true)
    end
    tmux.send_keys :Space, :Down
    tmux.until { |lines| assert_includes lines, '> 5' }
    tmux.send_keys :Down
    tmux.until { |lines| assert_includes lines, '> 6' }
    tmux.send_keys :Space
    wait do
      assert_equal %w[3 4 6], File.readlines(tempname, chomp: true)
    end
  end

  def test_preview_flags
    tmux.send_keys %(seq 10 | sed 's/^/:: /; s/$/  /' |
        #{FZF} --multi --preview 'echo {{2}/{s2}/{+2}/{+s2}/{q}/{n}/{+n}}'), :Enter
    tmux.until { |lines| assert_includes lines[1], ' {1/1  /1/1  //0/0} ' }
    tmux.send_keys '123'
    tmux.until { |lines| assert_includes lines[1], ' {////123//} ' }
    tmux.send_keys 'C-u', '1'
    tmux.until { |lines| assert_equal 2, lines.match_count }
    tmux.until { |lines| assert_includes lines[1], ' {1/1  /1/1  /1/0/0} ' }
    tmux.send_keys :BTab
    tmux.until { |lines| assert_includes lines[1], ' {10/10  /1/1  /1/9/0} ' }
    tmux.send_keys :BTab
    tmux.until { |lines| assert_includes lines[1], ' {10/10  /1 10/1   10  /1/9/0 9} ' }
    tmux.send_keys '2'
    tmux.until { |lines| assert_includes lines[1], ' {//1 10/1   10  /12//0 9} ' }
    tmux.send_keys '3'
    tmux.until { |lines| assert_includes lines[1], ' {//1 10/1   10  /123//0 9} ' }
  end

  def test_preview_asterisk
    tmux.send_keys %(seq 5 | #{FZF} --multi --preview 'echo [{}/{+}/{*}/{*n}]' --preview-window '+{1}'), :Enter
    tmux.until { |lines| assert_equal 5, lines.match_count }
    tmux.until { |lines| assert_includes lines[1], ' [1/1/1 2 3 4 5/0 1 2 3 4] ' }
    tmux.send_keys :BTab
    tmux.until { |lines| assert_includes lines[1], ' [2/1/1 2 3 4 5/0 1 2 3 4] ' }
    tmux.send_keys :BTab
    tmux.until { |lines| assert_includes lines[1], ' [3/1 2/1 2 3 4 5/0 1 2 3 4] ' }
    tmux.send_keys '5'
    tmux.until { |lines| assert_includes lines[1], ' [5/1 2/5/4] ' }
    tmux.send_keys '5'
    tmux.until { |lines| assert_includes lines[1], ' [/1 2//] ' }
  end

  def test_refresh_preview_with_all_matches
    tmux.send_keys "seq 5 | #{FZF} --preview 'echo q={q} matches=[{*}] | tee -a #{tempname}' --bind change:refresh-preview", :Enter
    tmux.until { |lines| assert lines.any_include?('q= matches=[1 2 3 4 5]') }
    # The change binding runs before the search finishes. Focus stays on 1.
    tmux.send_keys '1'
    tmux.until do |lines|
      assert_equal 1, lines.match_count
      assert lines.any_include?('q=1 matches=[1]')
    end
    assert_equal ['q= matches=[1 2 3 4 5]', 'q=1 matches=[1]'], File.readlines(tempname, chomp: true)
  end

  def test_refresh_preview_on_query_change
    tmux.send_keys "seq 5 | #{FZF} --preview 'echo q=[{q}] count=$FZF_MATCH_COUNT | tee -a #{tempname}' " \
                   '--bind change:refresh-preview', :Enter
    tmux.until { |lines| assert lines.any_include?('q=[] count=5') }
    tmux.send_keys '1'
    tmux.until { |lines| assert lines.any_include?('q=[1] count=1') }
    # A trailing space reuses the cached results for "1".
    tmux.send_keys :Space
    tmux.until { |lines| assert lines.any_include?('q=[1 ] count=1') }
    assert_equal ['q=[] count=5', 'q=[1] count=1', 'q=[1 ] count=1'], File.readlines(tempname, chomp: true)
  end

  def test_refresh_preview_with_search_override
    tmux.send_keys "seq 5 | #{FZF} --disabled --preview 'echo q={q} count=$FZF_MATCH_COUNT | tee -a #{tempname}' " \
                   "--bind 'change:refresh-preview,space:search(1)+refresh-preview'", :Enter
    tmux.until { |lines| assert lines.any_include?('q= count=5') }
    tmux.send_keys 'x'
    tmux.until { |lines| assert lines.any_include?('q=x count=5') }
    tmux.send_keys :Space
    tmux.until { |lines| assert lines.any_include?('q=x count=1') }
    assert_equal ['q= count=5', 'q=x count=5', 'q=x count=1'], File.readlines(tempname, chomp: true)
  end

  def check_refresh_preview_before_search(action, key)
    tmux.send_keys "seq 5 | #{FZF} --sync --disabled --preview 'echo q={q} count=$FZF_MATCH_COUNT | tee -a #{tempname}' " \
                   "--bind 'change:refresh-preview+#{action}'", :Enter
    tmux.until { |lines| assert lines.any_include?('q= count=5') }
    tmux.send_keys key
    tmux.until do |lines|
      assert_equal 1, lines.match_count
      assert lines.any_include?("q=#{key} count=1")
    end
    assert_equal ['q= count=5', "q=#{key} count=1"], File.readlines(tempname, chomp: true)
  end

  def test_refresh_preview_before_enabling_search
    check_refresh_preview_before_search('enable-search', '1')
  end

  def test_refresh_preview_before_search_override
    check_refresh_preview_before_search('search(1)', 'x')
  end

  def wait_for_preview_file
    # Bound the wait so a missing preview cannot hang the test.
    "for i in $(seq 50); do test -s #{tempname} && break; sleep .02; done"
  end

  def test_change_preview_before_transform
    tmux.send_keys "seq 5 | #{FZF} --sync --preview-window 0 " \
                   "--bind 'space:change-preview(echo READY >> #{tempname})+transform-header:#{wait_for_preview_file}; cat #{tempname}'", :Enter
    tmux.until { |lines| assert_equal 5, lines.match_count }
    tmux.send_keys :Space
    tmux.until { |lines| assert lines.any_include?('READY') }
    assert_equal %w[READY], File.readlines(tempname, chomp: true)
  end

  def test_refresh_preview_before_transform_on_change
    # The search cannot start until the transform returns. The preview must
    # see the new query now and the new count once the search finishes.
    tmux.send_keys "seq 5 | #{FZF} --sync --preview-window 0 " \
                   "--preview 'test -n {q} && echo q={q} count=$FZF_MATCH_COUNT >> #{tempname}' " \
                   "--bind 'change:refresh-preview+transform-header:#{wait_for_preview_file}; cat #{tempname}'", :Enter
    tmux.until { |lines| assert_equal 5, lines.match_count }
    tmux.send_keys '1'
    tmux.until do |lines|
      assert lines.any_include?('q=1 count=5')
      assert_equal 1, lines.match_count
    end
    wait { assert_equal ['q=1 count=5', 'q=1 count=1'], File.readlines(tempname, chomp: true) }
  end

  def test_refresh_preview_before_transform_search_with_same_results
    # The transform needs the preview to start, then keeps the search at 1.
    # A second invocation would interrupt the running preview.
    tmux.send_keys "seq 5 | #{FZF} --sync --query 1 " \
                   "--preview 'echo $FZF_QUERY >> #{tempname}; sleep .1; echo DONE-$FZF_QUERY' " \
                   "--bind 'change:refresh-preview+transform-search:#{wait_for_preview_file}; echo TRANSFORM >> #{tempname}; echo 1'", :Enter
    tmux.until { |lines| assert lines.any_include?('DONE-1 ') }
    File.truncate(tempname, 0)
    tmux.send_keys '2'
    tmux.until do |lines|
      assert lines.any_include?('DONE-12 ')
      assert_equal 1, lines.match_count
    end
    assert_equal %w[12 TRANSFORM], File.readlines(tempname, chomp: true)
  end

  def test_refresh_preview_before_wait_and_execute
    # Resume the refresh with the matching list before running the command.
    FileUtils.touch(tempname)
    tmux.send_keys "seq 5 | #{FZF} --sync --preview-window 0 " \
                   "--preview 'test -n {q} && echo count=$FZF_MATCH_COUNT >> #{tempname}' " \
                   "--bind 'change:refresh-preview+wait+execute-silent(#{wait_for_preview_file}; echo EXEC >> #{tempname})'", :Enter
    tmux.until { |lines| assert_equal 5, lines.match_count }
    tmux.send_keys '1'
    tmux.until { |lines| assert_equal 1, lines.match_count }
    wait { assert_equal %w[count=1 EXEC], File.readlines(tempname, chomp: true) }
  end

  def test_refresh_preview_before_execute_and_search
    # The command needs the current count, then enabling search changes it.
    tmux.send_keys "seq 5 | #{FZF} --sync --disabled --query 1 " \
                   "--preview 'echo count=$FZF_MATCH_COUNT | tee -a #{tempname}' " \
                   "--bind 'space:refresh-preview+execute-silent(#{wait_for_preview_file}; echo EXEC >> #{tempname})+enable-search'", :Enter
    tmux.until { |lines| assert lines.any_include?('count=5') }
    File.truncate(tempname, 0)
    tmux.send_keys :Space
    tmux.until do |lines|
      assert_equal 1, lines.match_count
      assert lines.any_include?('count=1')
    end
    assert_equal %w[count=5 EXEC count=1], File.readlines(tempname, chomp: true)
  end

  def test_show_preview_before_enabling_search
    # Neither the query nor the focused item changes when search resumes.
    tmux.send_keys "seq 5 | #{FZF} --sync --disabled --query 1 --preview-window hidden " \
                   "--preview 'echo count=$FZF_MATCH_COUNT | tee -a #{tempname}' --bind 'space:show-preview+enable-search'", :Enter
    tmux.until { |lines| assert_equal 5, lines.match_count }
    tmux.send_keys :Space
    tmux.until do |lines|
      assert_equal 1, lines.match_count
      assert lines.any_include?('count=1')
    end
    assert_equal ['count=1'], File.readlines(tempname, chomp: true)
  end

  def test_refresh_preview_after_query_and_layout_change
    # The header change requests a list redraw before the search finishes.
    tmux.send_keys "seq 5 | #{FZF} --preview 'echo count=$FZF_MATCH_COUNT | tee -a #{tempname}' " \
                   "--bind 'space:change-query(1)+change-header(HEAD)+refresh-preview'", :Enter
    tmux.until { |lines| assert lines.any_include?('count=5') }
    tmux.send_keys :Space
    tmux.until do |lines|
      assert lines.any_include?('HEAD')
      assert lines.any_include?('count=1')
    end
    assert_equal %w[count=5 count=1], File.readlines(tempname, chomp: true)
  end

  def test_refresh_preview_after_restoring_query
    # Restoring the original query in the same binding skips the search.
    tmux.send_keys "seq 5 | #{FZF} --prompt BEFORE --preview 'echo q=[{q}] prompt=$FZF_PROMPT' " \
                   "--bind 'space:change-query(1)+refresh-preview+clear-query+change-prompt(AFTER)," \
                   "x:change-query(2)+refresh-preview+execute-silent(:)+clear-query+change-prompt(DONE)'", :Enter
    tmux.until { |lines| assert lines.any_include?('q=[] prompt=BEFORE') }
    tmux.send_keys :Space
    tmux.until { |lines| assert lines.any_include?('q=[] prompt=AFTER') }
    # Even if a command started the preview early, it must not keep the temporary query.
    tmux.send_keys :x
    tmux.until { |lines| assert lines.any_include?('q=[] prompt=DONE') }
  end

  def test_preview_after_multi_changes_query
    tmux.send_keys "seq 10 20 | #{FZF} -m --no-sort --preview 'echo item={}' --bind 'multi:change-query(1)'", :Enter
    tmux.until { |lines| assert lines.any_include?('item=10') }
    tmux.send_keys :Tab
    tmux.until { |lines| assert_equal 10, lines.match_count }
    tmux.send_keys :Up
    tmux.until { |lines| assert lines.any_include?('item=11') }
  end

  def test_preview_asterisk_with_same_focus_and_count
    tmux.send_keys "printf 'ab\\na\\nb\\n' | #{FZF} --no-sort --query a --preview 'echo matches=[{*}]' " \
                   "--bind 'space:change-query(b)'", :Enter
    tmux.until { |lines| assert lines.any_include?('matches=[ab a]') }
    tmux.send_keys :Space
    tmux.until { |lines| assert lines.any_include?('matches=[ab b]') }
  end

  def test_preview_asterisk_at_eof
    File.mkfifo(tempname)
    tmux.send_keys "(seq 5; cat #{FIFONAME}) | #{FZF} --preview 'echo {*}; seq 100; cat #{tempname}' " \
                   "--bind 'space:preview-bottom,load:change-prompt(LOADED)'", :Enter
    tmux.until { |lines| assert_includes lines[1], ' 1 2 3 4 5 ' }
    File.open(FIFONAME, 'w') do |input|
      input.puts 6
      input.flush
      tmux.until { |lines| assert_includes lines[1], ' 1 2 3 4 5 6 ' }
      tmux.send_keys :Space
      tmux.until { |lines| assert_includes lines[-2], ' 100 ' }
    end
    # After EOF, let the preview finish and check that it kept its position.
    tmux.until { |lines| assert_includes lines.last, 'LOADED' }
    File.write(tempname, "LAST\n")
    lines = tmux.until { |screen| assert_includes screen[1], '/102 ' }
    assert_includes lines[-2], ' 100 '
  end

  def test_preview_script_image_dimensions
    assert tmux.resize(width: 80, height: 24)
    Dir.mktmpdir do |dir|
      File.write(File.join(dir, 'file'), "#!/bin/sh\necho image/png\n")
      File.write(File.join(dir, 'chafa'), "#!/bin/sh\necho \"$2\"\n")
      FileUtils.chmod(0o755, Dir.children(dir).map { |name| File.join(dir, name) })
      tmux.send_keys "export PATH=#{dir.shellescape}:$PATH; unset KITTY_WINDOW_ID GHOSTTY_RESOURCES_DIR", :Enter
      [
        %w[16 8 40 40x7],
        %w[16+0 8 40 40x8],
        %w[16 4+4 40 80x24],
        %w[16 08 40 40x7],
        %w[16 8 20+20 80x24]
      ].each do |top, lines, columns, expected|
        tmux.send_keys "FZF_PREVIEW_TOP=#{top} FZF_PREVIEW_LINES=#{lines} FZF_PREVIEW_COLUMNS=#{columns} #{BASE}/bin/fzf-preview.sh image.png", :Enter
        tmux.until { |output| assert_equal expected, output.last }
      end
    end
  end

  def test_preview_file
    tmux.send_keys %[(echo foo bar; echo bar foo) | #{FZF} --multi --preview 'cat {+f} {+f2} {+nf} {+fn}' --print0], :Enter
    tmux.until { |lines| assert_includes lines[1], ' foo barbar00 ' }
    tmux.send_keys :BTab
    tmux.until { |lines| assert_includes lines[1], ' foo barbar00 ' }
    tmux.send_keys :BTab
    tmux.until { |lines| assert_includes lines[1], ' foo barbar foobarfoo0101 ' }
  end

  def test_preview_file_cleanup_on_exit
    Dir.mktmpdir do |dir|
      tmux.send_keys "seq 5 | TMPDIR=#{dir.shellescape} #{FZF} --sync " \
                     "--preview 'cat {f}; echo FIRST-{}; sleep 10' --preview2 'cat {+f}; echo SECOND-{}; sleep 10'; echo DONE", :Enter
      tmux.until do |lines|
        assert_equal 5, lines.match_count
        assert lines.any_include?('FIRST-1')
        assert lines.any_include?('SECOND-1')
      end
      files = Dir.glob(File.join(dir, 'fzf-temp-*'))
      assert_equal 2, files.length
      tmux.send_keys :Up
      tmux.until do |lines|
        assert lines.any_include?('FIRST-2')
        assert lines.any_include?('SECOND-2')
      end
      files.each { |file| refute_path_exists file }
      tmux.send_keys :Enter
      tmux.until { |lines| assert_includes lines, 'DONE' }
      assert_empty Dir.glob(File.join(dir, 'fzf-temp-*'))
    end
  end

  def test_preview_file_cleanup_on_start_failure
    Dir.mktmpdir do |dir|
      assert tmux.resize(width: 80, height: 24)
      tmux.send_keys "seq 5 | TMPDIR=#{dir.shellescape} #{FZF} --sync --with-shell '/no-such-shell -c' " \
                     "--preview 'cat {f}' --preview2 'cat {+f}'", :Enter
      tmux.until do |lines|
        assert_includes lines[1], 'no-such-shell'
        assert_includes lines[13], 'no-such-shell'
        assert_empty Dir.glob(File.join(dir, 'fzf-temp-*'))
      end
    end
  end

  def test_preview_file_quoting
    Dir.mktmpdir do |dir|
      tmpdir = File.join(dir, "fzf's temp files")
      Dir.mkdir(tmpdir)
      tmux.send_keys %(echo foo bar | TMPDIR=#{tmpdir.shellescape} #{FZF} --preview 'cat {f} "{+rf1}"'), :Enter
      tmux.until do |lines|
        assert_includes lines[1], ' foo bar '
        assert_includes lines[2], ' foo '
      end
    end
  end

  def test_preview_q_no_match
    tmux.send_keys %(: | #{FZF} --preview 'echo foo {q} foo'), :Enter
    tmux.until { |lines| assert_equal 0, lines.match_count }
    tmux.until { |lines| assert_includes lines[1], ' foo  foo' }
    tmux.send_keys 'bar'
    tmux.until { |lines| assert_includes lines[1], ' foo bar foo' }
    tmux.send_keys 'C-u'
    tmux.until { |lines| assert_includes lines[1], ' foo  foo' }
  end

  def test_preview_q_no_match_with_initial_query
    tmux.send_keys %(: | #{FZF} --preview 'echo 1. /{q}/{q:1}/; echo 2. /{q:..}/{q:2}/{q:-1}/; echo 3. /{q:s-2}/{q:-2}/{q:x}/' --query 'foo bar'), :Enter
    tmux.until { |lines| assert_equal 0, lines.match_count }
    tmux.until { |lines| assert_includes lines[1], '1. /foo bar/foo/' }
    tmux.until { |lines| assert_includes lines[2], '2. /foo bar/bar/bar/' }
    tmux.until { |lines| assert_includes lines[3], '3. /foo /foo/{q:x}/' }
  end

  def test_preview_update_on_select
    tmux.send_keys %(seq 10 | fzf -m --preview 'echo {+}' --bind a:toggle-all),
                   :Enter
    tmux.until { |lines| assert_equal 10, lines.match_count }
    tmux.send_keys 'a'
    tmux.until { |lines| assert(lines.any? { |line| line.include?(' 1 2 3 4 5 ') }) }
    tmux.send_keys 'a'
    tmux.until { |lines| lines.each { |line| refute_includes line, ' 1 2 3 4 5 ' } }
  end

  def test_preview_correct_tab_width_after_ansi_reset_code
    writelines(["\x1b[31m+\x1b[m\t\x1b[32mgreen"])
    tmux.send_keys "#{FZF} --preview 'cat #{tempname}'", :Enter
    tmux.until { |lines| assert_includes lines[1], ' +       green ' }
  end

  def test_preview_nowrap_truncates_colored_tabs_at_actual_column
    assert tmux.resize(width: 80, height: 12)
    # The first tab would advance to column 16. The second needs just one space.
    preview = 'printf "1234567\033[31mA\tZ\033[0m\n1234567\033[31m\tfits\033[0m\n"; seq 7; echo END'
    tmux.send_keys "seq 5 | #{FZF} --tabstop 8 --preview '#{preview}' --preview-window right,15,nowrap", :Enter
    tmux.until do |lines|
      assert_includes lines[1], ' 1234567A '
      assert_includes lines[2], ' 1234567 fits '
      assert_includes lines[-2], ' END '
    end
  end

  def test_preview_bindings_with_default_preview
    tmux.send_keys "seq 10 | #{FZF} --preview 'echo [{}]' --bind 'a:preview(echo [{}{}]),b:preview(echo [{}{}{}]),c:refresh-preview'", :Enter
    tmux.until { |lines| lines.match_count == 10 }
    tmux.until { |lines| assert_includes lines[1], '[1]' }
    tmux.send_keys 'a'
    tmux.until { |lines| assert_includes lines[1], '[11]' }
    tmux.send_keys 'c'
    tmux.until { |lines| assert_includes lines[1], '[1]' }
    tmux.send_keys 'b'
    tmux.until { |lines| assert_includes lines[1], '[111]' }
    tmux.send_keys :Up
    tmux.until { |lines| assert_includes lines[1], '[2]' }
  end

  def test_preview_bindings_without_default_preview
    tmux.send_keys "seq 10 | #{FZF} --bind 'a:preview(echo [{}{}]),b:preview(echo [{}{}{}]),c:refresh-preview'", :Enter
    tmux.until { |lines| lines.match_count == 10 }
    tmux.until { |lines| refute_includes lines[1], '1' }
    tmux.send_keys 'a'
    tmux.until { |lines| assert_includes lines[1], '[11]' }
    tmux.send_keys 'c' # does nothing
    tmux.until { |lines| assert_includes lines[1], '[11]' }
    tmux.send_keys 'b'
    tmux.until { |lines| assert_includes lines[1], '[111]' }
    tmux.send_keys 9
    tmux.until { |lines| lines.match_count == 1 }
    tmux.until { |lines| refute_includes lines[1], '2' }
    tmux.until { |lines| assert_includes lines[1], '[111]' }
  end

  def test_preview_scroll_begin_constant
    tmux.send_keys "echo foo 123 321 | #{FZF} --preview 'seq 1000' --preview-window left:+123", :Enter
    tmux.until { |lines| assert_match %r{1/1}, lines[-2] }
    tmux.until { |lines| assert_match %r{123.*123/1000}, lines[1] }
  end

  def test_preview_scroll_begin_expr
    tmux.send_keys "echo foo 123 321 | #{FZF} --preview 'seq 1000' --preview-window left:+{3}", :Enter
    tmux.until { |lines| assert_match %r{1/1}, lines[-2] }
    tmux.until { |lines| assert_match %r{321.*321/1000}, lines[1] }
  end

  def test_preview_scroll_begin_and_offset
    ['echo foo 123 321', 'echo foo :123: 321'].each do |input|
      tmux.send_keys "#{input} | #{FZF} --preview 'seq 1000' --preview-window left:+{2}-2", :Enter
      tmux.until { |lines| assert_match %r{1/1}, lines[-2] }
      tmux.until { |lines| assert_match %r{121.*121/1000}, lines[1] }
      tmux.send_keys 'C-c'
    end
  end

  def test_preview_clear_screen
    tmux.send_keys %{seq 100 | #{FZF} --preview 'for i in $(seq 300); do (( i % 200 == 0 )) && printf "\\033[2J"; echo "[$i]"; sleep 0.001; done'}, :Enter
    tmux.until { |lines| lines.match_count == 100 }
    tmux.until { |lines| lines[1]&.include?('[200]') }
  end

  def test_preview_window_follow
    file = Tempfile.new('fzf-follow')
    file.sync = true

    tmux.send_keys %(seq 100 | #{FZF} --preview 'echo start; tail -f "#{file.path}"' --preview-window follow --bind 'up:preview-up,down:preview-down,space:change-preview-window:follow|nofollow' --preview-window '~4'), :Enter
    tmux.until { |lines| lines.match_count == 100 }

    # Write to the temporary file, and check if the preview window is showing
    # the last line of the file
    tmux.until { |lines| assert_includes lines[1], 'start' }
    3.times { file.puts _1 } # header lines
    1000.times { file.puts _1 }
    tmux.until { |lines| assert_includes lines[1], '/1004' }
    tmux.until { |lines| assert_includes lines[-2], '999' }

    # Scroll the preview window and fzf should stop following the file content
    tmux.send_keys :Up
    tmux.until { |lines| assert_includes lines[-2], '998' }
    file.puts 'foo', 'bar'
    tmux.until do |lines|
      assert_includes lines[1], '/1006'
      assert_includes lines[-2], '998'
    end

    # Scroll back to the bottom and fzf should start following the file again
    %w[999 foo bar].each do |item|
      wait do
        tmux.send_keys :Down
        tmux.until { |lines| assert_includes lines[-2], item }
      end
    end
    file.puts 'baz'
    tmux.until do |lines|
      assert_includes lines[1], '/1007'
      assert_includes lines[-2], 'baz'
    end

    # Scroll upwards to stop following
    tmux.send_keys :Up
    wait { assert_includes lines[-2], 'bar' }
    file.puts 'aaa'
    tmux.until do |lines|
      assert_includes lines[1], '/1008'
      assert_includes lines[-2], 'bar'
    end

    # Manually enable following
    tmux.send_keys :Space
    tmux.until { |lines| assert_includes lines[-2], 'aaa' }
    file.puts 'bbb'
    tmux.until do |lines|
      assert_includes lines[1], '/1009'
      assert_includes lines[-2], 'bbb'
    end

    # Disable following
    tmux.send_keys :Space
    file.puts 'ccc', 'ddd'
    tmux.until do |lines|
      assert_includes lines[1], '/1011'
      assert_includes lines[-2], 'bbb'
    end
  rescue StandardError
    file.close
    file.unlink
  end

  def test_toggle_preview_wrap
    tmux.send_keys "#{FZF} --preview 'for i in $(seq $FZF_PREVIEW_COLUMNS); do echo -n .; done; echo wrapped; echo 2nd line' --bind ctrl-w:toggle-preview-wrap", :Enter
    2.times do
      tmux.until { |lines| assert_includes lines[2], '2nd line' }
      tmux.send_keys 'C-w'
      tmux.until do |lines|
        assert_includes lines[2], 'wrapped'
        assert_includes lines[3], '2nd line'
      end
      tmux.send_keys 'C-w'
    end
  end

  def test_change_preview_window_preserves_wrap_toggle
    # https://github.com/junegunn/fzf/issues/4791
    tmux.send_keys "#{FZF} --preview 'for i in $(seq $FZF_PREVIEW_COLUMNS); do echo -n .; done; echo -n .; echo wrapped; echo 2nd line' " \
                   "--preview-window 'right,nowrap,border-rounded' " \
                   '--bind ctrl-w:toggle-preview-wrap ' \
                   '--bind ctrl-r:change-preview-window:border-bold', :Enter
    sleep(2)
    # Initial: nowrap, rounded border. The long line is truncated; "wrapped" is hidden.
    tmux.until do |lines|
      assert_includes lines[2], '2nd line'
      assert(lines.any? { it.include?('╭') })
    end
    # Toggle wrap on.
    tmux.send_keys 'C-w'
    tmux.until do |lines|
      assert_includes lines[2], 'wrapped'
      assert_includes lines[3], '2nd line'
    end
    # change-preview-window swaps the border to bold; wrap state must persist.
    tmux.send_keys 'C-r'
    tmux.until do |lines|
      assert(lines.any? { it.include?('┏') })  # border actually changed
      refute(lines.any? { it.include?('╭') })
      assert_includes lines[2], 'wrapped'      # wrap was preserved
      assert_includes lines[3], '2nd line'
    end
  end

  def test_change_preview_window_overrides_wrap_explicitly
    # When the new spec sets wrap/nowrap explicitly, it should still win.
    tmux.send_keys "#{FZF} --preview 'for i in $(seq $FZF_PREVIEW_COLUMNS); do echo -n .; done; echo -n .; echo wrapped; echo 2nd line' " \
                   "--preview-window 'right,wrap' " \
                   '--bind ctrl-r:change-preview-window:nowrap', :Enter
    # Initial: wrap is on.
    tmux.until do |lines|
      assert_includes lines[2], 'wrapped'
      assert_includes lines[3], '2nd line'
    end
    # Explicit nowrap in the spec must override the (initially wrapped) state.
    tmux.send_keys 'C-r'
    tmux.until { |lines| assert_includes lines[2], '2nd line' }
  end

  def test_preview_follow_wrap
    tmux.send_keys "seq 1 | #{FZF} --preview 'seq 1000' --preview-window right,2,follow,wrap", :Enter
    tmux.until { |lines| assert_equal 1, lines.match_count }
    tmux.until do |lines|
      idx = lines.rindex { it.include?('│ 10 │') }
      assert_includes lines[idx + 1], '│ ↳  │'
      assert_includes lines[idx + 2], '│ ↳  │'
    end
  end

  def test_preview_page_with_fixed_header
    tmux.send_keys "seq 5 | #{FZF} --preview 'seq 30' --preview-window 'down,6,~2' " \
                   "--bind 'd:preview-page-down,u:preview-page-up,j:preview-half-page-down,k:preview-half-page-up'", :Enter
    tmux.until { |lines| assert_includes lines[-2], ' 6 ' }
    tmux.send_keys :d
    tmux.until do |lines|
      assert_includes lines[-5], ' 7 '
      assert_includes lines[-2], ' 10 '
    end
    tmux.send_keys :k
    tmux.until { |lines| assert_includes lines[-5], ' 5 ' }
    tmux.send_keys :j
    tmux.until { |lines| assert_includes lines[-5], ' 7 ' }
    tmux.send_keys :u
    tmux.until { |lines| assert_includes lines[-5], ' 3 ' }
  end

  def test_preview_page_with_wrapped_header_and_body
    assert tmux.resize(width: 80, height: 12)
    tmux.send_keys "seq 5 | #{FZF} --preview 'echo #{'x' * 90}; echo #{'y' * 90}; seq 30' " \
                   "--preview-window 'down,6,~1,wrap' --bind 'd:preview-page-down,u:preview-page-up'", :Enter
    tmux.until { |lines| assert_includes lines[-2], ' 2 ' }
    tmux.send_keys :d
    tmux.until { |lines| assert_includes lines[-5], ' 3 ' }
    tmux.send_keys :u
    tmux.until do |lines|
      assert_includes lines[-5], ' yyy'
      assert_includes lines[-2], ' 2 '
    end
  end

  def test_preview_page_cycle_with_initial_offset
    tmux.send_keys "seq 5 | #{FZF} --preview 'seq 6' --preview-window 'down,9,+4,cycle' " \
                   '--bind u:preview-page-up', :Enter
    tmux.until { |lines| assert_includes lines[-10], ' 4 ' }
    tmux.send_keys :u
    tmux.until { |lines| assert_includes lines[-10], ' 1 ' }
  end

  def test_preview_half_page_cycle_with_initial_offset
    tmux.send_keys "seq 5 | #{FZF} --preview 'seq 6' --preview-window 'down,14,+4,cycle' " \
                   '--bind u:preview-half-page-up', :Enter
    tmux.until { |lines| assert_includes lines[-15], ' 4 ' }
    tmux.send_keys :u
    tmux.until { |lines| assert_includes lines[-15], ' 1 ' }
  end

  def test_preview_page_cycle_after_resize
    tmux.send_keys "seq 5 | #{FZF} --preview 'seq 6' --preview-window 'down,3,cycle' " \
                   "--bind 'd:preview-page-down,u:preview-page-up,space:change-preview-window(down,9,cycle)'", :Enter
    tmux.until { |lines| assert_includes lines[-4], ' 1 ' }
    tmux.send_keys :d
    tmux.until { |lines| assert_includes lines[-4], ' 4 ' }
    tmux.send_keys :Space
    tmux.until { |lines| assert_includes lines[-10], ' 4 ' }
    tmux.send_keys :u
    tmux.until { |lines| assert_includes lines[-10], ' 1 ' }
  end

  def test_preview_page_cycle_with_fixed_header
    tmux.send_keys "seq 5 | #{FZF} --preview 'seq 12' --preview-window 'down,6,~2,cycle' " \
                   '--bind d:preview-page-down,u:preview-page-up', :Enter
    tmux.until { |lines| assert_includes lines[-5], ' 3 ' }
    tmux.send_keys :u
    tmux.until { |lines| assert_includes lines[-5], ' 9 ' }
    tmux.send_keys :d
    tmux.until { |lines| assert_includes lines[-5], ' 3 ' }
  end

  def test_preview_bottom_with_wrapped_header
    assert tmux.resize(width: 80, height: 12)
    tmux.send_keys "seq 5 | #{FZF} --scrollbar '|#' --preview 'echo #{'x' * 54}; seq 100' " \
                   "--preview-window 'right,50%,~1' --bind 'w:toggle-preview-wrap,b:preview-bottom'", :Enter
    tmux.until { |lines| assert_includes lines[2], '#' }
    tmux.send_keys :w
    tmux.until do |lines|
      refute_includes lines[2], '#'
      assert_includes lines[3], '#'
    end
    tmux.send_keys :b
    tmux.until do |lines|
      assert_includes lines[3], ' 93 '
      assert_includes lines[-2], ' 100 '
    end
  end

  def test_preview_bottom_with_long_word_in_header
    assert tmux.resize(width: 80, height: 12)
    # The wrap sign on the second row pushes the end of the word onto a third row.
    tmux.send_keys "seq 5 | #{FZF} --preview 'echo #{'x' * 72}; seq 100' " \
                   "--preview-window 'right,36,~1,wrap-word,follow' --bind 't:preview-top,b:preview-bottom'", :Enter
    tmux.until { |lines| assert_includes lines[-2], ' 100 ' }
    tmux.send_keys :t
    tmux.until { |lines| assert_includes lines[4], ' 1 ' }
    tmux.send_keys :b
    tmux.until { |lines| assert_includes lines[-2], ' 100 ' }
  end

  def test_preview_bottom_with_double_width_header
    assert tmux.resize(width: 80, height: 12)
    # Only 17 characters fit on the first row and 16 after the wrap sign.
    tmux.send_keys "seq 5 | #{FZF} --preview 'echo #{'漢' * 34}; seq 100' " \
                   "--preview-window 'right,35,~1,wrap,follow' --bind 't:preview-top,b:preview-bottom,w:toggle-preview-wrap-word'", :Enter
    tmux.until { |lines| assert_includes lines[-2], ' 100 ' }
    tmux.send_keys :w, :t
    tmux.until { |lines| assert_includes lines[4], ' 1 ' }
    tmux.send_keys :b
    tmux.until { |lines| assert_includes lines[-2], ' 100 ' }
  end

  def test_preview_bottom_with_colored_tab_in_wrapped_header
    assert tmux.resize(width: 80, height: 12)
    # A color change at the wrap boundary should leave the tab one column wide.
    preview = 'printf "%039d\033[31m\t%032d\033[0m\n" 0 0; seq 100'
    tmux.send_keys "seq 5 | #{FZF} --tabstop 8 --preview '#{preview}' " \
                   "--preview-window 'right,39,~1,wrap,follow' --bind 't:preview-top,b:preview-bottom'", :Enter
    tmux.until { |lines| assert_includes lines[-2], ' 100 ' }
    tmux.send_keys :t
    tmux.until { |lines| assert_includes lines[3], ' 1 ' }
    tmux.send_keys :b
    tmux.until { |lines| assert_includes lines[-2], ' 100 ' }
  end

  def test_preview_bottom_keeps_follow_when_header_and_body_fit
    assert tmux.resize(width: 80, height: 12)
    tmux.send_keys "seq 5 | #{FZF} --preview 'seq 10; cat #{FIFONAME} >/dev/null; seq 11 40' " \
                   "--preview-window '~2,follow' --bind 'b:preview-bottom+change-prompt(READY)'", :Enter
    tmux.until do |lines|
      assert_includes lines[-2], ' 10 '
      refute_includes lines[1], '/10 '
    end
    tmux.send_keys :b
    tmux.until { |lines| assert_includes lines.last, 'READY' }
    File.write(FIFONAME, "\n")
    tmux.until { |lines| assert_includes lines[-2], ' 40 ' }
  end

  def check_paused_follow_after_resize(action, offset)
    assert tmux.resize(width: 80, height: 12)
    tmux.send_keys "seq 5 | #{FZF} --preview 'seq 12; cat #{FIFONAME} >/dev/null; seq 13 40' " \
                   "--preview-window follow --bind 't:preview-top,space:#{action}+change-prompt(READY)'", :Enter
    tmux.until { |lines| assert_includes lines[1], ' 3/12 ' }
    tmux.send_keys :t
    tmux.until { |lines| assert_includes lines[1], ' 1/12 ' }
    # The top and bottom now coincide. Only preview-bottom should resume follow.
    assert tmux.resize(height: 24)
    tmux.until { |lines| assert_includes lines[12], ' 12 ' }
    tmux.send_keys :Space
    tmux.until { |lines| assert_includes lines.last, 'READY' }
    File.write(FIFONAME, "\n")
    tmux.until { |lines| assert_includes lines[1], " #{offset}/40 " }
  end

  def test_preview_top_keeps_follow_paused_after_resize
    check_paused_follow_after_resize('preview-top', 1)
  end

  def test_preview_bottom_resumes_follow_after_resize
    check_paused_follow_after_resize('preview-bottom', 19)
  end

  def test_preview_up_keeps_follow_paused_on_larger_last_page
    assert tmux.resize(width: 80, height: 12)
    tmux.send_keys "seq 5 | #{FZF} --preview 'seq 100; cat #{FIFONAME} >/dev/null; seq 101 200' " \
                   '--preview-window follow --bind u:preview-up', :Enter
    tmux.until { |lines| assert_includes lines[1], ' 91/100 ' }
    tmux.send_keys :u
    tmux.until { |lines| assert_includes lines[1], ' 90/100 ' }
    assert tmux.resize(height: 24)
    tmux.until { |lines| assert_includes lines[11], ' 100 ' }
    # Line 89 is now on the last page, but we're still scrolling up.
    tmux.send_keys :u
    tmux.until { |lines| assert_includes lines[1], ' 89/100 ' }
    File.write(FIFONAME, "\n")
    tmux.until { |lines| assert_includes lines[1], ' 89/200 ' }
  end

  def test_preview_wrap_after_indented_kitty_image
    assert tmux.resize(width: 80, height: 5)
    image = '    \033_Ga=p,i=1,q=2\033\134'
    # Only text on the same line as the image inherits its indentation.
    preview = %(printf "#{image}LABEL\\n#{image}\\n1234567890\\nAFTER\\n")
    tmux.send_keys "seq 2 | #{FZF} --preview '#{preview}' --preview-window right,10,wrap,follow,noinfo", :Enter
    tmux.until do |lines|
      assert_includes lines[1], '│     LABEL '
      assert_includes lines[2], '│ 1234567890 '
      assert_includes lines[3], '│ AFTER '
    end
  end

  def test_scroll_past_preview_image
    # fzf treats an iTerm image as taking up the entire preview. The first
    # line leaves room only for a wireframe until we scroll down.
    preview = 'printf "BEFORE\n\033]1337;File=inline=1:QQ==\a\nAFTER\n"'
    tmux.send_keys "seq 5 | #{FZF} --preview '#{preview}' --bind d:preview-down", :Enter
    tmux.until { |lines| assert_includes lines[1], '│ BEFORE ' }
    tmux.send_keys :d
    tmux.until { |lines| assert_includes lines[1], ' 2/3 ' }
    tmux.send_keys :d
    tmux.until { |lines| assert_includes lines[1], '│ AFTER ' }
  end

  def test_scroll_past_preview_image_before_redraw
    preview = 'printf "\033]1337;File=inline=1:QQ==\a\nAFTER\n"'
    tmux.send_keys "seq 5 | #{FZF} --preview '#{preview}' " \
                   "--bind 'w:toggle-preview-wrap+preview-down,d:change-preview-window(down,10)+preview-down,t:preview-top'", :Enter
    tmux.until { |lines| assert_includes lines[1], ' 1/2 ' }
    tmux.send_keys :w
    tmux.until { |lines| assert_includes lines[1], '│ AFTER ' }
    tmux.send_keys :t
    tmux.until { |lines| assert_includes lines[1], ' 1/2 ' }
    tmux.send_keys :d
    tmux.until { |lines| assert_includes lines[-11], '│ AFTER ' }
  end

  def test_no_scroll_past_preview_image_with_trailing_blank_line
    preview = '[ {} = 1 ] && echo BEFORE || printf "\033]1337;File=inline=1:QQ==\a\n\n"'
    tmux.send_keys "seq 5 | #{FZF} --preview '#{preview}' " \
                   "--bind 'd:preview-down+change-prompt(READY),w:toggle-preview-wrap+preview-down+change-prompt(WRAP)'", :Enter
    tmux.until { |lines| assert_includes lines[1], '│ BEFORE ' }
    tmux.send_keys :Up
    tmux.until { |lines| refute_includes lines[1], 'BEFORE' }
    tmux.send_keys :d
    lines = tmux.until { |screen| assert_includes screen.last, 'READY' }
    refute_includes lines[1], '/2 '
    tmux.send_keys :w
    lines = tmux.until { |screen| assert_includes screen.last, 'WRAP' }
    refute_includes lines[1], '/2 '
  end

  def test_preview_follow_with_kitty_transmission_in_header
    # The first line transmits a pixel without displaying it.
    preview = 'printf "\033_Ga=t,f=24,s=1,v=1,q=2;AAAA\033\134\nHEADER\n"; seq 8'
    tmux.send_keys "seq 2 | #{FZF} --preview '#{preview}' --preview-window 'down,4,~2,follow,noinfo' " \
                   "--bind 's:change-preview-window(down,2,wrap)'", :Enter
    tmux.until do |lines|
      assert_includes lines[-5], ' HEADER '
      assert_includes lines[-4], ' 6 '
      assert_includes lines[-2], ' 8 '
    end
    # Two header lines still leave one row for the body in a two-row window.
    tmux.send_keys :s
    tmux.until do |lines|
      assert_includes lines[-3], ' HEADER '
      assert_includes lines[-2], ' 8 '
    end
  end

  def test_preview_follow_with_fixed_header_and_trailing_image
    preview = 'printf "HEAD\nBEFORE\n\033]1337;File=inline=1:QQ==\a\n\n\033[?25h\n"'
    tmux.send_keys "seq 5 | #{FZF} --preview '#{preview}' --preview-window 'down,4,~1,follow' " \
                   "--bind 't:preview-top,b:preview-bottom'", :Enter
    # The fixed header leaves room only for a wireframe. Keep it on the last page.
    check_bottom = proc do |lines|
      assert_includes lines[-5], ' HEAD '
      assert_includes lines[-5], ' 3/5 '
      assert_includes lines[-4], '┌╌'
    end
    tmux.until(&check_bottom)
    tmux.send_keys :t
    tmux.until { |lines| assert_includes lines[-4], ' BEFORE ' }
    tmux.send_keys :b
    tmux.until(&check_bottom)
  end

  def test_preview_offset_ignores_blank_lines_after_image
    preview = 'printf "HEAD\nBEFORE\n\033]1337;File=inline=1:QQ==\a\n\n"'
    tmux.send_keys "seq 5 | #{FZF} --preview '#{preview}' --preview-window 'down,4,~1,+4' " \
                   "--bind 'd:preview-down+change-prompt(DOWN),t:preview-top,b:change-preview-window(+99,cycle)'", :Enter
    check_image = proc do |lines|
      assert_includes lines[-5], ' 3/4 '
      assert_includes lines[-4], '┌╌'
    end
    tmux.until(&check_image)
    tmux.send_keys :d
    tmux.until { |lines| assert_includes lines[-7], 'DOWN' }
    tmux.until(&check_image)
    tmux.send_keys :t
    tmux.until { |lines| assert_includes lines[-4], ' BEFORE ' }
    tmux.send_keys :b
    tmux.until(&check_image)
    tmux.send_keys :d
    tmux.until { |lines| assert_includes lines[-4], ' BEFORE ' }
  end

  def test_preview_scrollbar_follows_wrapped_output
    assert tmux.resize(width: 80, height: 12)
    preview = "seq 20 | sed s/$/abcdefghij/; cat #{FIFONAME} >/dev/null; seq 21 30"
    tmux.send_keys "seq 5 | #{FZF} --scrollbar '|#' --preview '#{preview}' --preview-window 'right,10,wrap,follow' " \
                   "--bind 't:preview-top'", :Enter
    tmux.until { |lines| assert_includes lines[-3], '20abc' }
    tmux.send_keys :t
    tmux.until { |lines| assert_includes lines[1], '#' }
    # Ten rows fit five lines. Dragging to the bottom should resume follow.
    tmux.drag(79, 2, 79, 11)
    tmux.until do |lines|
      assert_includes lines[1], '16/20'
      assert_includes lines[-3], '20abc'
      assert_includes lines[-2], '#'
    end
    File.write(FIFONAME, "\n")
    tmux.until { |lines| assert_includes lines[-2], ' 30 ' }
  end

  def test_preview_follow_remeasures_wrapping_after_clear
    assert tmux.resize(width: 80, height: 12)
    # The two frames have the same line count, but only the first wraps.
    preview = "seq 20 | sed s/$/abcdefghij/; cat #{FIFONAME} >/dev/null; printf \"\\033[2J\"; seq 20"
    tmux.send_keys "seq 5 | #{FZF} --preview '#{preview}' --preview-window 'right,10,wrap,follow'", :Enter
    tmux.until { |lines| assert_includes lines[1], '16/20' }
    File.write(FIFONAME, "\n")
    tmux.until do |lines|
      assert_includes lines[1], '11/20'
      assert_includes lines[-2], ' 20 '
    end
  end

  def test_resize_preview_follow_with_wrapped_header
    assert tmux.resize(width: 140, height: 12)
    tmux.send_keys "seq 5 | #{FZF} --preview 'echo #{'x' * 54}; seq 100' --preview-window 'right,50%,~1,wrap,follow'", :Enter
    tmux.until { |lines| assert_includes lines[2], ' 92 ' }
    assert tmux.resize(width: 80)
    tmux.until do |lines|
      assert_includes lines[3], ' 93 '
      assert_includes lines[-2], ' 100 '
    end
  end

  def test_preview_follow_wrap_long_line
    tmux.send_keys %(seq 1 | #{FZF} --preview "seq 2; yes yes | head -10000 | tr '\n' ' '" --preview-window follow,wrap --bind up:preview-up,down:preview-down), :Enter
    tmux.until do |lines|
      assert_equal 1, lines.match_count
      assert lines.any_include?('3/3 │')
    end
    tmux.send_keys :Up
    tmux.until { |lines| assert lines.any_include?('2/3 │') }
    tmux.send_keys :Up
    tmux.until { |lines| assert lines.any_include?('1/3 │') }
    tmux.send_keys :Down
    tmux.until { |lines| assert lines.any_include?('2/3 │') }
  end

  def test_preview_follow_delayed_output
    # The second preview takes longer than the 'Loading' delay
    preview = 'case {} in 1) seq 1000;; *) sleep 1; seq 100;; esac; sleep 1000'
    tmux.send_keys %(seq 3 | #{FZF} --preview '#{preview}' --preview-window follow --bind ctrl-k:preview-up), :Enter
    tmux.until { |lines| assert lines.any_include?('/1000') }
    [[], %w[C-k C-k]].each do |scroll|
      tmux.send_keys(*scroll) unless scroll.empty?
      tmux.send_keys :Up
      tmux.until { |lines| assert(lines.any? { it.match?(/│ 100\s+│/) }) }
      tmux.send_keys :Down
      tmux.until { |lines| assert(lines.any? { it.match?(/│ 1000\s+│/) }) }
    end
  end

  def test_close
    tmux.send_keys "seq 100 | #{FZF} --preview 'echo foo' --bind ctrl-c:close", :Enter
    tmux.until { |lines| assert_equal 100, lines.match_count }
    tmux.until { |lines| assert_includes lines[1], 'foo' }
    tmux.send_keys 'C-c'
    tmux.until { |lines| refute_includes lines[1], 'foo' }
    tmux.send_keys '10'
    tmux.until { |lines| assert_equal 2, lines.match_count }
    tmux.send_keys 'C-c'
    tmux.send_keys 'C-l', 'closed'
    tmux.until { |lines| assert_includes lines[0], 'closed' }
  end

  def test_preview_header
    tmux.send_keys "seq 100 | #{FZF} --bind ctrl-k:preview-up+preview-up,ctrl-j:preview-down+preview-down+preview-down --preview 'seq 1000' --preview-window 'top:+{1}:~3'", :Enter
    tmux.until { |lines| assert_equal 100, lines.match_count }
    top5 = ->(lines) { lines.drop(1).take(5).map { |s| s[/[0-9]+/] } }
    tmux.until do |lines|
      assert_includes lines[1], '4/1000'
      assert_equal(%w[1 2 3 4 5], top5[lines])
    end
    tmux.send_keys '55'
    tmux.until do |lines|
      assert_equal 1, lines.match_count
      assert_equal(%w[1 2 3 55 56], top5[lines])
    end
    tmux.send_keys 'C-J'
    tmux.until do |lines|
      assert_equal(%w[1 2 3 58 59], top5[lines])
    end
    tmux.send_keys :BSpace
    tmux.until do |lines|
      assert_equal 19, lines.match_count
      assert_equal(%w[1 2 3 5 6], top5[lines])
    end
    tmux.send_keys 'C-K'
    tmux.until { |lines| assert_equal(%w[1 2 3 4 5], top5[lines]) }
  end

  def test_change_preview_window
    tmux.send_keys "seq 1000 | #{FZF} --preview 'echo [[{}]]' --no-preview-border --bind '" \
                   'a:change-preview(echo __{}__),' \
                   'b:change-preview-window(down)+change-preview(echo =={}==)+change-preview-window(up),' \
                   'c:change-preview(),d:change-preview-window(hidden),' \
                   "e:preview(printf ::%${FZF_PREVIEW_COLUMNS}s{})+change-preview-window(up),f:change-preview-window(up,wrap)'", :Enter
    tmux.until { |lines| assert_equal 1000, lines.match_count }
    tmux.until { |lines| assert_includes lines[0], '[[1]]' }

    # change-preview action permanently changes the preview command set by --preview
    tmux.send_keys 'a'
    tmux.until { |lines| assert_includes lines[0], '__1__' }
    tmux.send_keys :Up
    tmux.until { |lines| assert_includes lines[0], '__2__' }

    # When multiple change-preview-window actions are bound to a single key,
    # the last one wins and the updated options are immediately applied to the new preview
    tmux.send_keys 'b'
    tmux.until { |lines| assert_equal '==2==', lines[0] }
    tmux.send_keys :Up
    tmux.until { |lines| assert_equal '==3==', lines[0] }

    # change-preview with an empty preview command closes the preview window
    tmux.send_keys 'c'
    tmux.until { |lines| refute_includes lines[0], '==' }

    # change-preview again to re-open the preview window
    tmux.send_keys 'a'
    tmux.until { |lines| assert_equal '__3__', lines[0] }

    # Hide the preview window with hidden flag
    tmux.send_keys 'd'
    tmux.until { |lines| refute_includes lines[0], '__3__' }

    # One-off preview
    tmux.send_keys 'e'
    tmux.until do |lines|
      assert_equal '::', lines[0]
      refute_includes lines[1], '3'
    end

    # Wrapped
    tmux.send_keys 'f'
    tmux.until do |lines|
      assert_equal '::', lines[0]
      assert_equal '↳   3', lines[1]
    end
  end

  def test_change_preview_window_should_not_reset_change_preview
    tmux.send_keys "#{FZF} --preview-window up,border-none --bind 'start:change-preview(echo hello)' --bind 'enter:change-preview-window(border-left)'", :Enter
    tmux.until { |lines| assert_includes lines, 'hello' }
    tmux.send_keys :Enter
    tmux.until { |lines| assert_includes lines, '│ hello' }
  end

  def test_change_preview_window_rotate
    tmux.send_keys "seq 100 | #{FZF} --preview-window left,border-none --preview 'echo hello' --bind '" \
                   "a:change-preview-window(right|down|up|hidden|)'", :Enter
    tmux.until { |lines| assert(lines.any? { _1.include?('100/100') }) }
    3.times do
      tmux.until { |lines| lines[0].start_with?('hello') }
      tmux.send_keys 'a'
      tmux.until { |lines| lines[0].end_with?('hello') }
      tmux.send_keys 'a'
      tmux.until { |lines| lines[-1].start_with?('hello') }
      tmux.send_keys 'a'
      tmux.until { |lines| assert_equal 'hello', lines[0] }
      tmux.send_keys 'a'
      tmux.until { |lines| refute_includes lines[0], 'hello' }
      tmux.send_keys 'a'
    end
  end

  def test_change_preview_window_rotate_hidden
    tmux.send_keys "seq 100 | #{FZF} --preview-window hidden --preview 'echo =={}==' --bind '" \
                   "a:change-preview-window(nohidden||down,1|)'", :Enter
    tmux.until { |lines| assert_equal 100, lines.match_count }
    tmux.until { |lines| refute_includes lines[1], '==1==' }
    tmux.send_keys 'a'
    tmux.until { |lines| assert_includes lines[1], '==1==' }
    tmux.send_keys 'a'
    tmux.until { |lines| refute_includes lines[1], '==1==' }
    tmux.send_keys 'a'
    tmux.until { |lines| assert_includes lines[-2], '==1==' }
    tmux.send_keys 'a'
    tmux.until { |lines| refute_includes lines[-2], '==1==' }
    tmux.send_keys 'a'
    tmux.until { |lines| assert_includes lines[1], '==1==' }
  end

  def test_change_preview_window_rotate_hidden_down
    tmux.send_keys "seq 100 | #{FZF} --bind '?:change-preview-window:up||down|' --preview 'echo =={}==' --preview-window hidden,down,1", :Enter
    tmux.until { |lines| assert_equal 100, lines.match_count }
    tmux.until { |lines| refute_includes lines[1], '==1==' }
    tmux.send_keys '?'
    tmux.until { |lines| assert_includes lines[1], '==1==' }
    tmux.send_keys '?'
    tmux.until { |lines| refute_includes lines[1], '==1==' }
    tmux.send_keys '?'
    tmux.until { |lines| assert_includes lines[-2], '==1==' }
    tmux.send_keys '?'
    tmux.until { |lines| refute_includes lines[-2], '==1==' }
    tmux.send_keys '?'
    tmux.until { |lines| assert_includes lines[1], '==1==' }
  end

  def test_drag_list_border_next_to_borderless_preview
    assert tmux.resize(width: 80, height: 24)
    tmux.send_keys "seq 5 | #{FZF} --list-border rounded --no-scrollbar --preview 'seq 100' --preview-window left,50%,border-none", :Enter
    tmux.until { |lines| assert_equal 40, lines.first&.index('╭') }
    tmux.drag(41, 3, 45, 3)
    tmux.until do |lines|
      assert_equal 44, lines.first&.index('╭')
      assert_includes lines.first, '1/100'
    end
  end

  def test_drag_list_border_across_footer
    assert tmux.resize(width: 80, height: 24)
    tmux.send_keys "seq 100 | #{FZF} --reverse --style full:rounded --footer FOOTER --preview 'echo PREVIEW' " \
                   "--preview-window down,30% --bind 'space:change-prompt(READY)'", :Enter
    tmux.until { |lines| assert_includes lines[18], 'PREVIEW' }
    # The footer occupies three rows between the list and preview borders.
    tmux.click(10, 14)
    tmux.send_keys :Space
    tmux.until do |lines|
      assert_includes lines[1], 'READY'
      assert_includes lines[18], 'PREVIEW'
    end
    tmux.drag(20, 14, 20, 12)
    tmux.until { |lines| assert_includes lines[16], 'PREVIEW' }
  end

  def test_drag_list_border_below_top_preview
    assert tmux.resize(width: 80, height: 24)
    tmux.send_keys "seq 100 | #{FZF} --style full:rounded --footer FOOTER --preview 'echo PREVIEW' --preview-window up,30%", :Enter
    tmux.until { |lines| assert_includes lines[8], 'FOOTER' }
    tmux.drag(10, 11, 10, 13)
    tmux.until do |lines|
      assert_includes lines[10], 'FOOTER'
      assert lines[12].start_with?('╭')
    end
  end

  def test_resize_terminal_during_preview_drag
    assert tmux.resize(width: 80, height: 24)
    tmux.send_keys "seq 5 | #{FZF} --preview 'echo PREVIEW' --preview-border rounded --preview-window right,50% " \
                   "--bind 'space:change-prompt(READY)'", :Enter
    tmux.until { |lines| assert_equal 40, lines.first&.index('╭') }
    tmux.send_mouse("\e[<0;41;10M\e[<32;45;10M")
    tmux.until { |lines| assert_equal 44, lines.first&.index('╭') }
    assert tmux.resize(width: 120)
    tmux.until { |lines| assert_equal 84, lines.first&.index('╭') }
    # The old drag must stop. A new press should resize the preview normally.
    tmux.send_mouse("\e[<32;49;10M\e[<0;49;10m")
    tmux.send_keys :Space
    tmux.until do |lines|
      assert_includes lines.last, 'READY'
      assert_equal 84, lines.first&.index('╭')
    end
    tmux.drag(85, 10, 89, 10)
    tmux.until { |lines| assert_equal 88, lines.first&.index('╭') }
  end

  def test_drag_preview_across_layout_threshold
    assert tmux.resize(width: 120, height: 40)
    tmux.send_keys "seq 100 | #{FZF} --preview 'seq 100' --preview-border=rounded --preview-window 'right,40%,<30(down,40%)'", :Enter
    tmux.until { |lines| assert_equal 72, lines.first&.index('╭') }

    # Narrow the right preview from 48 to 24 columns without switching axes.
    tmux.drag(73, 10, 97, 10)
    tmux.until { |lines| assert_equal 96, lines.first&.index('╭') }

    # The configured 40% still controls the threshold on terminal resize.
    assert tmux.resize(width: 60)
    tmux.until { |lines| assert lines[24]&.start_with?('╭') }
    assert tmux.resize(width: 120)
    tmux.until { |lines| assert_equal 96, lines.first&.index('╭') }
  end

  def test_large_preview_opened_by_action
    assert tmux.resize(width: 80, height: 24)
    # 19 preview rows, two borders, one result, the info line and the prompt.
    tmux.send_keys "seq 100 | #{FZF} --preview-window down,19,border-rounded " \
                   "--bind 'space:preview(echo height=$FZF_PREVIEW_LINES)'", :Enter
    tmux.until { |lines| assert_equal 100, lines.match_count }
    tmux.send_keys :Space
    tmux.until { |lines| assert_includes lines[4], 'height=19' }
  end

  def test_drag_and_reset_alternative_preview
    assert tmux.resize(width: 80, height: 24)
    spec = 'right,40%,<40(down,40%)'
    tmux.send_keys "seq 100 | #{FZF} --preview 'echo PREVIEW' --preview-window '#{spec}' " \
                   "--bind 'space:change-preview-window(),a:change-preview-window(#{spec})+change-prompt(READY)'", :Enter
    tmux.until { |lines| assert_includes lines[16], 'PREVIEW' }
    tmux.drag(20, 16, 20, 19)
    tmux.until { |lines| assert_includes lines[19], 'PREVIEW' }
    tmux.send_keys :Space
    tmux.until { |lines| assert_includes lines[16], 'PREVIEW' }

    # Reapplying the same layout replaces the alternative options.
    tmux.send_keys :a
    tmux.until { |lines| assert_includes lines[14], 'READY' }
    tmux.drag(40, 16, 40, 19)
    tmux.until { |lines| assert_includes lines[19], 'PREVIEW' }
  end

  def test_change_preview_window_rechecks_threshold
    assert tmux.resize(width: 80, height: 24)
    tmux.send_keys "seq 100 | #{FZF} --preview 'echo PREVIEW' --preview-window 'right,40%,<40(down,40%)' " \
                   "--bind 'space:change-preview-window(75%)'", :Enter
    tmux.until { |lines| assert_includes lines[16], 'PREVIEW' }
    tmux.send_keys :Space
    tmux.until { |lines| assert_includes lines[1], 'PREVIEW' }
  end

  def test_change_preview_window_leaves_hidden_alternative
    assert tmux.resize(width: 80, height: 24)
    tmux.send_keys "seq 100 | #{FZF} --preview 'echo item={}' --preview-window 'right,40%,<40(down,40%,hidden)' " \
                   "--bind 'space:change-preview-window(75%|)'", :Enter
    tmux.until { |lines| assert_includes lines, '> 1' }
    tmux.send_keys :Space
    tmux.until { |lines| assert_includes lines[1], 'item=1 ' }
    tmux.send_keys :Space, :Up
    tmux.until { |lines| assert_includes lines, '> 2' }
    tmux.send_keys :Space
    tmux.until { |lines| assert_includes lines[1], 'item=2 ' }
  end

  def test_reset_dragged_alternative_preserves_wrap_toggle
    assert tmux.resize(width: 80, height: 24)
    tmux.send_keys "seq 100 | #{FZF} --preview 'echo #{'x' * 32}wrapped' --preview-window 'right,40%,rounded,<40(left,40%)' " \
                   "--bind 'space:change-preview-window(),a:toggle-preview-wrap'", :Enter
    tmux.until { |lines| assert_equal 31, lines.first&.index('╮') }
    tmux.drag(32, 10, 26, 10)
    tmux.until { |lines| assert_equal 25, lines.first&.index('╮') }
    tmux.send_keys :a
    tmux.until { |lines| assert_includes lines[2], 'wrapped' }
    tmux.send_keys :Space
    tmux.until do |lines|
      assert_equal 31, lines.first&.index('╮')
      assert_includes lines[2], 'wrapped'
    end
  end

  def test_change_preview_window_restores_alternative_wrap
    tmux.send_keys "seq 100 | #{FZF} --preview 'echo 1234567890WRAPPED; echo SECOND' --preview-window '<9999(left,10,nowrap)' " \
                   "--bind 'space:change-preview-window(<9999(right,10,wrap)|)'", :Enter
    tmux.until { |lines| assert_includes lines[2], 'SECOND' }
    tmux.send_keys :Space
    tmux.until { |lines| assert_includes lines[2], 'WRAPPED' }
    tmux.send_keys :Space
    tmux.until { |lines| assert_includes lines[2], 'SECOND' }
  end

  def test_change_preview_window_preserves_alternative_visibility
    tmux.send_keys "seq 100 | #{FZF} --preview 'echo item={}' --preview-window 'right,40%,<9999(left,40%,hidden)' " \
                   "--bind 'space:toggle-preview,a:change-preview-window(41%)+change-prompt(READY)'", :Enter
    tmux.until { |lines| assert_includes lines, '> 1' }
    tmux.send_keys :Space
    tmux.until { |lines| assert_includes lines[1], 'item=1 ' }
    tmux.send_keys :a
    tmux.until do |lines|
      assert_includes lines.last, 'READY'
      assert_includes lines[1], 'item=1 '
    end
  end

  def test_reset_after_one_off_preview_with_hidden_alternative
    tmux.send_keys "seq 100 | #{FZF} --preview-window '<9999(left,hidden)' " \
                   "--bind 'space:preview(echo PREVIEW),a:change-preview-window()+change-prompt(READY)'", :Enter
    tmux.until { |lines| assert_includes lines, '> 1' }
    tmux.send_keys :Space
    tmux.until { |lines| assert_includes lines[1], 'PREVIEW' }
    tmux.send_keys :a
    tmux.until do |lines|
      assert_equal 'READY', lines.last
      refute lines.any_include?('PREVIEW')
    end
  end

  def test_one_off_preview_preserves_alternative_wrap_toggle
    cmd = 'echo 1234567890WRAPPED; echo NEXT'
    tmux.send_keys "seq 5 | #{FZF} --preview '#{cmd}' --preview-window '<9999(left,10,hidden,nowrap)' " \
                   "--bind 'a:preview(#{cmd}),w:toggle-preview-wrap,b:toggle-preview,c:change-preview-window()+change-prompt(READY)'", :Enter
    tmux.until { |lines| assert_includes lines, '> 1' }
    tmux.send_keys :a
    tmux.until { |lines| assert_includes lines[2], 'NEXT' }
    tmux.send_keys :w
    tmux.until { |lines| assert_includes lines[2], 'WRAPPED' }
    tmux.send_keys :c
    tmux.until { |lines| assert_equal 'READY', lines.last }
    tmux.send_keys :b
    tmux.until { |lines| assert_includes lines[2], 'WRAPPED' }
  end

  def test_one_off_preview_preserves_alternative_visibility_toggle
    tmux.send_keys "seq 5 | #{FZF} --preview 'echo DEFAULT' --preview-window '<9999(left,hidden)' " \
                   "--bind 'a:preview(echo ONCE),b:toggle-preview,c:change-preview-window()+change-prompt(READY)'", :Enter
    tmux.until { |lines| assert_includes lines, '> 1' }
    tmux.send_keys :a
    tmux.until { |lines| assert_includes lines[1], 'ONCE' }
    tmux.send_keys :b
    tmux.until { |lines| assert_equal '>', lines.last }
    tmux.send_keys :b
    tmux.until { |lines| assert_includes lines[1], 'DEFAULT' }
    tmux.send_keys :c
    tmux.until do |lines|
      assert_includes lines.last, 'READY'
      assert_includes lines[1], 'DEFAULT'
    end
  end

  def test_preview_action_with_next_alternative
    tmux.send_keys "seq 100 | #{FZF} --preview-window 'right,40%,<9999(next,1)' " \
                   "--bind 'space:preview(echo PREVIEW),h:change-preview-window(<9999(next,1,hidden))+change-prompt(DONE)'", :Enter
    tmux.until { |lines| assert_equal 100, lines.match_count }
    tmux.send_keys :Space
    tmux.until do |lines|
      assert_includes lines[-4], 'PREVIEW'
      assert_equal '>', lines.last
    end
    tmux.send_keys :h
    tmux.until do |lines|
      assert_equal 'DONE', lines.last
      refute lines.any_include?('PREVIEW')
    end
  end

  def test_change_preview_window_to_zero_with_alternative
    tmux.send_keys "seq 100 | #{FZF} --preview 'echo {} >> #{tempname}; echo item={}' --preview-window 'right,40%,<9999(hidden)' " \
                   "--bind 'space:change-preview-window(0|default)'", :Enter
    tmux.until { |lines| assert_includes lines, '> 1' }
    tmux.send_keys :Space
    wait do
      assert_path_exists tempname
      assert_equal %w[1], File.readlines(tempname, chomp: true)
    end
    tmux.send_keys :Up, :Space
    tmux.until { |lines| assert_includes lines[1], 'item=2 ' }
  end

  def test_one_off_preview_survives_zero_size
    tmux.send_keys "seq 5 | #{FZF} --preview-window '0,hidden,+11' " \
                   "--bind 'a:preview(seq 100; touch #{tempname}),b:change-preview-window(50%|0),j:preview-down'", :Enter
    tmux.until { |lines| assert_equal 5, lines.match_count }
    tmux.send_keys :a
    wait { assert_path_exists tempname }
    tmux.send_keys :b
    tmux.until { |lines| assert_includes lines[1], ' 11/100 ' }
    tmux.send_keys :j
    tmux.until { |lines| assert_includes lines[1], ' 12/100 ' }
    tmux.send_keys :b
    tmux.until { |lines| assert_equal '>', lines.last }
    tmux.send_keys :b
    tmux.until { |lines| assert_includes lines[1], ' 12/100 ' }
  end

  def test_one_off_preview_offset_uses_original_item
    tmux.send_keys "printf '11\\n51\\n' | #{FZF} --preview-window '0,+{1}' " \
                   "--bind 'a:preview(seq 100 | sed s/^/{}-/; touch #{tempname}),b:change-preview-window(50%)'", :Enter
    tmux.until { |lines| assert_includes lines, '> 11' }
    tmux.send_keys :a
    wait { assert_path_exists tempname }
    tmux.send_keys :Up
    tmux.until { |lines| assert_includes lines, '> 51' }
    tmux.send_keys :b
    tmux.until { |lines| assert_includes lines[1], ' 11-11 ' }
  end

  def test_change_preview_window_applies_scroll_from_zero
    assert tmux.resize(width: 80, height: 24)
    tmux.send_keys "echo 22 | #{FZF} --preview 'seq 100; echo {} >> #{tempname}' --preview-window 'right,0,+{1}/2' " \
                   "--bind 'space:change-preview-window(50%|0),j:preview-down,t:preview-top'", :Enter
    wait { assert_path_exists tempname }
    tmux.send_keys :Space
    # The preview has 22 rows, so the initial offset is 22 - 11.
    tmux.until { |lines| assert_includes lines[1], ' 11/100 ' }
    tmux.send_keys :j
    tmux.until { |lines| assert_includes lines[1], ' 12/100 ' }
    tmux.send_keys :Space
    tmux.until { |lines| assert_equal '>', lines.last }
    tmux.send_keys :Space
    tmux.until { |lines| assert_includes lines[1], ' 12/100 ' }
    # A deliberate jump to the top is also a manual scroll position.
    tmux.send_keys :t
    tmux.until { |lines| assert_includes lines[1], ' 1/100 ' }
    tmux.send_keys :Space
    tmux.until { |lines| assert_equal '>', lines.last }
    tmux.send_keys :Space
    tmux.until { |lines| assert_includes lines[1], ' 1/100 ' }
    assert_equal %w[22], File.readlines(tempname, chomp: true)
  end

  def test_change_preview_window_from_zero_while_streaming
    # Allow the first chunk to reach the zero-sized preview before opening it.
    preview = "seq 10; sleep 0.3; touch #{tempname}; cat #{FIFONAME} >/dev/null; seq 11 100"
    tmux.send_keys "seq 5 | #{FZF} --preview '#{preview}' --preview-window '0,+51' " \
                   "--bind 'space:change-preview-window(50%)+change-prompt(OPEN)'", :Enter
    wait { assert_path_exists tempname }
    tmux.send_keys :Space
    tmux.until { |lines| assert_includes lines.last, 'OPEN' }
    File.write(FIFONAME, "\n")
    tmux.until { |lines| assert_includes lines[1], ' 51/100 ' }
  end

  def test_preview_clear_at_zero_resets_scroll
    tmux.send_keys "seq 5 | #{FZF} --preview 'printf \"\\033[2J\"; seq 100; touch #{tempname}' " \
                   "--preview-window '0,+51' --bind 'space:change-preview-window(50%)'", :Enter
    wait { assert_path_exists tempname }
    tmux.send_keys :Space
    tmux.until { |lines| assert_includes lines[1], ' 1/100 ' }
  end

  def test_change_preview_window_scroll_after_clear
    preview = "printf \"\\033[2J\"; seq 30; cat #{FIFONAME} >/dev/null; seq 31 100"
    tmux.send_keys "echo 51 | #{FZF} --preview '#{preview}' --preview-window '+11' " \
                   "--bind 'space:change-preview-window(+{1})'", :Enter
    tmux.until { |lines| assert_includes lines[1], ' 1/30 ' }
    tmux.send_keys :Space
    tmux.until { |lines| assert_includes lines[1], ' 30/30 ' }
    File.write(FIFONAME, "\n")
    tmux.until { |lines| assert_includes lines[1], ' 51/100 ' }
  end

  def test_change_preview_window_changes_scroll_at_zero
    tmux.send_keys "seq 5 | #{FZF} --preview 'seq 100' --preview-window '50%,+11' " \
                   "--bind 'space:change-preview-window(0,+51|50%,+51)'", :Enter
    tmux.until { |lines| assert_includes lines[1], ' 11/100 ' }
    tmux.send_keys :Space
    tmux.until { |lines| assert_equal '>', lines.last }
    tmux.send_keys :Space
    tmux.until { |lines| assert_includes lines[1], ' 51/100 ' }
  end

  def test_preview_fractional_offset_with_streaming_header
    assert tmux.resize(width: 80, height: 24)
    tmux.send_keys "seq 5 | #{FZF} --preview 'seq 3; cat #{FIFONAME} >/dev/null; seq 4 100' " \
                   "--preview-window '~3,+14/2'", :Enter
    tmux.until { |lines| assert_includes lines[1], '│ 3 ' }
    File.write(FIFONAME, "\n")
    # Once the header is fixed, half the remaining 19 rows is 9.
    tmux.until do |lines|
      assert_includes lines[1], ' 5/100 '
      assert_includes lines[4], '│ 5 '
    end
  end

  def test_preview_fractional_offset_with_streaming_kitty_header
    preview = 'printf "\033_Ga=t,f=24,s=1,v=1,q=2;AAAA\033\134\nFIRST\nSECOND\n"'
    tmux.send_keys "seq 2 | #{FZF} --preview '#{preview}; cat #{FIFONAME} >/dev/null; seq 8' " \
                   "--preview-window 'down,3,~3,+6/1,noinfo'", :Enter
    tmux.until { |lines| assert_includes lines[-4], ' SECOND ' }
    File.write(FIFONAME, "\n")
    # Once the header is fixed, subtract one body row from line 6.
    tmux.until do |lines|
      assert_includes lines[-4], ' FIRST '
      assert_includes lines[-3], ' SECOND '
      assert_includes lines[-2], ' 2 '
    end
  end

  def test_pending_offset_keeps_visible_preview_streaming
    preview = "echo 1; cat #{FIFONAME} >/dev/null; seq 2 70; cat #{FIFONAME} >/dev/null; seq 71 120"
    tmux.send_keys "seq 5 | #{FZF} --preview '#{preview}' " \
                   "--bind 'space:change-preview-window(+101)+change-prompt(READY),t:preview-top+change-prompt(TOP)'", :Enter
    tmux.until { |lines| assert_includes lines[1], '│ 1 ' }
    tmux.send_keys :Space
    tmux.until { |lines| assert_includes lines.last, 'READY' }
    File.write(FIFONAME, "\n")
    tmux.until { |lines| assert_includes lines[1], ' 1/70 ' }
    tmux.send_keys :t
    tmux.until { |lines| assert_includes lines.last, 'TOP' }
    File.write(FIFONAME, "\n")
    tmux.until { |lines| assert_includes lines[1], ' 1/120 ' }
  end

  def test_manual_scroll_cancels_pending_preview_offset
    tmux.send_keys "seq 5 | #{FZF} --preview 'seq 30; cat #{FIFONAME} >/dev/null; seq 31 100' " \
                   "--bind 'space:change-preview-window(+51),t:preview-top'", :Enter
    tmux.until { |lines| assert_includes lines[1], ' 1/30 ' }
    tmux.send_keys :Space
    tmux.until { |lines| assert_includes lines[1], ' 30/30 ' }
    tmux.send_keys :t
    tmux.until { |lines| assert_includes lines[1], ' 1/30 ' }
    File.write(FIFONAME, "\n")
    tmux.until { |lines| assert_includes lines[1], ' 1/100 ' }
  end

  def test_change_preview_window_applies_active_scroll
    assert tmux.resize(width: 80, height: 24)
    tmux.send_keys "seq 100 | #{FZF} --preview 'seq 100' --preview-window 'right,40%,+4,<40(left,40%,+11)' " \
                   "--bind 'space:change-preview-window(75%|)'", :Enter
    tmux.until { |lines| assert_includes lines[1], ' 11/100 ' }
    tmux.send_keys :Space
    tmux.until { |lines| assert_includes lines[1], ' 4/100 ' }
    tmux.send_keys :Space
    tmux.until { |lines| assert_includes lines[1], ' 11/100 ' }
  end

  def test_change_preview_window_to_scrollable_preview
    assert tmux.resize(width: 80, height: 24)
    tmux.send_keys "seq 100 | #{FZF} --preview 'seq 14' --bind 'space:change-preview-window(down,4,+9)'", :Enter
    tmux.until { |lines| assert_includes lines[14], ' 14 ' }
    tmux.send_keys :Space
    tmux.until { |lines| assert_includes lines[-5], ' 9/14 ' }
  end

  def test_scroll_after_change_preview_window
    assert tmux.resize(width: 80, height: 24)
    tmux.send_keys "seq 5 | #{FZF} --preview 'seq 14' " \
                   "--bind 't:change-preview-window(down,4,+11)+preview-top,b:change-preview-window(down,4)+preview-bottom,r:change-preview-window()'", :Enter
    tmux.until { |lines| assert_includes lines[14], ' 14 ' }
    tmux.send_keys :t
    tmux.until { |lines| assert_includes lines[-5], ' 1/14 ' }
    tmux.send_keys :r
    tmux.until { |lines| assert_includes lines[14], ' 14 ' }
    tmux.send_keys :b
    tmux.until { |lines| assert_includes lines[-5], ' 11/14 ' }
  end

  def test_change_preview_window_before_output
    preview = "echo {} >> #{tempname}; [ {} = 11 ] || cat #{FIFONAME} >/dev/null; seq 100 | sed s/^/{}-/"
    tmux.send_keys "printf '11\\n51\\n' | #{FZF} --preview '#{preview}' --preview-window right,+11 " \
                   "--bind 'space:change-preview-window(down,4,+{1})+change-prompt(READY)'", :Enter
    tmux.until { |lines| assert_includes lines[1], ' 11/100 ' }
    tmux.send_keys :Up
    tmux.until { |lines| assert_includes lines[1], 'Loading' }
    tmux.send_keys :Space
    tmux.until { |lines| assert_includes lines[-7], 'READY' }
    File.write(FIFONAME, "\n")
    tmux.until do |lines|
      assert_includes lines[-5], ' 51/100 '
      assert_includes lines[-4], ' 51-52 '
    end
    assert_equal %w[11 51], File.readlines(tempname, chomp: true)
  end

  def test_change_preview_window_while_waiting_for_offset
    tmux.send_keys "seq 5 | #{FZF} --preview 'seq 100; cat #{FIFONAME}' --preview-window right,+150 " \
                   "--bind 'space:change-preview-window(+11)'", :Enter
    tmux.until { |lines| assert_includes lines[1], 'Loading' }
    tmux.send_keys :Space
    tmux.until { |lines| assert_includes lines[1], ' 11/100 ' }
  end

  def test_resize_applies_alternative_scroll_and_follow
    assert tmux.resize(width: 80, height: 24)
    tmux.send_keys "seq 100 | #{FZF} --preview 'seq 100' --preview-window 'right,50%,follow,<50(left,40%,nofollow,+11)'", :Enter
    tmux.until { |lines| assert_includes lines[1], ' 11/100 ' }
    assert tmux.resize(width: 120)
    tmux.until { |lines| assert_includes lines[1], ' 79/100 ' }
    assert tmux.resize(width: 80)
    tmux.until { |lines| assert_includes lines[1], ' 11/100 ' }
  end

  def test_resize_applies_inherited_scroll_after_follow
    assert tmux.resize(width: 120, height: 24)
    tmux.send_keys "seq 5 | #{FZF} --preview 'seq 100' --preview-window 'right,50%,follow,+11,<50(left,40%,nofollow)'", :Enter
    tmux.until { |lines| assert_includes lines[1], ' 79/100 ' }
    assert tmux.resize(width: 80)
    tmux.until { |lines| assert_includes lines[1], ' 11/100 ' }
  end

  def test_drag_preview_follow
    assert tmux.resize(width: 80, height: 24)
    tmux.send_keys "seq 100 | #{FZF} --preview 'seq 100' --preview-window down,40%,follow --bind up:preview-up", :Enter
    tmux.until { |lines| assert_includes lines[16], ' 94/100 ' }
    tmux.drag(20, 16, 20, 19)
    tmux.until { |lines| assert_includes lines[19], ' 97/100 ' }
    tmux.drag(20, 19, 20, 16)
    tmux.until { |lines| assert_includes lines[16], ' 94/100 ' }

    # Scrolling up pauses following, even across another drag.
    tmux.send_keys :Up
    tmux.until { |lines| assert_includes lines[16], ' 93/100 ' }
    tmux.drag(20, 16, 20, 19)
    tmux.until { |lines| assert_includes lines[19], ' 93/100 ' }
  end

  def test_resize_preserves_paused_follow_with_wrapping
    assert tmux.resize(width: 80, height: 24)
    # Each of the 20 lines takes two rows in the 22-row preview.
    tmux.send_keys "seq 5 | #{FZF} --preview 'seq 20 | sed s/$/#{'x' * 52}/' " \
                   '--preview-window right,50%,follow,wrap --bind up:preview-up', :Enter
    tmux.until { |lines| assert_includes lines[1], '10/20' }
    tmux.send_keys :Up
    tmux.until { |lines| assert_includes lines[1], '9/20' }
    assert tmux.resize(width: 78)
    tmux.until do |lines|
      assert_equal 78, lines.first&.length
      assert_includes lines[1], '9/20'
    end
  end

  def test_change_preview_window_follows_alternative
    tmux.send_keys "seq 100 | #{FZF} --preview 'seq 100; cat #{FIFONAME}' --preview-window 'right,<9999(left)' " \
                   "--bind 'space:change-preview-window(<9999(left,follow))+change-prompt(READY)'", :Enter
    tmux.until { |lines| assert_includes lines[1], ' 1/100 ' }
    tmux.send_keys :Space
    tmux.until { |lines| assert_includes lines.last, 'READY' }
    File.write(FIFONAME, "LAST\n")
    tmux.until { |lines| assert_includes lines[-2], 'LAST' }
  end

  def test_change_preview_window_cycle_without_body
    tmux.send_keys "seq 100 | #{FZF} --preview 'seq 100' --preview-window left,+11 " \
                   "--bind 'space:change-preview-window(right,+5,cycle,~100)+change-prompt(READY)'", :Enter
    tmux.until { |lines| assert_includes lines[1], ' 11/100 ' }
    tmux.send_keys :Space
    tmux.until do |lines|
      assert_includes lines.last, 'READY'
      assert_includes lines[1], ' 5/100 '
    end
  end

  def test_drag_preview_across_fixed_header_height
    assert tmux.resize(width: 80, height: 24)
    tmux.send_keys "seq 5 | #{FZF} --preview 'seq 100' --preview-window 'down,40%,~4'", :Enter
    tmux.until { |lines| assert_includes lines[16], ' 5/100 ' }
    # A four-row preview has no space below a four-line fixed header.
    tmux.drag(20, 16, 20, 19)
    tmux.until { |lines| assert_includes lines[19], ' 1/100 ' }
    tmux.drag(20, 19, 20, 16)
    tmux.until { |lines| assert_includes lines[16], ' 5/100 ' }
  end

  def test_preview_cycle_with_fixed_header
    assert tmux.resize(width: 80, height: 24)
    tmux.send_keys "seq 5 | #{FZF} --preview 'seq 100' --preview-window 'right,cycle,~2,+11' " \
                   "--bind 't:preview-top,b:preview-bottom,up:preview-up,down:preview-down'", :Enter
    tmux.until { |lines| assert_includes lines[1], ' 11/100 ' }
    tmux.send_keys :t
    tmux.until { |lines| assert_includes lines[1], ' 3/100 ' }
    tmux.send_keys :Up
    tmux.until { |lines| assert_includes lines[1], ' 100/100 ' }
    tmux.send_keys :Down
    tmux.until { |lines| assert_includes lines[1], ' 3/100 ' }
    tmux.send_keys :b
    tmux.until do |lines|
      assert_includes lines[1], ' 81/100 '
      assert_includes lines[-2], ' 100 '
    end
  end

  def test_resize_to_cyclic_preview_with_fixed_header
    assert tmux.resize(width: 80, height: 24)
    tmux.send_keys "seq 5 | #{FZF} --preview 'seq 100' --preview-window 'right,50%,cycle,~2,<50(left,40%,+11)' " \
                   "--bind 'space:change-preview-window(+120)'", :Enter
    tmux.until { |lines| assert_includes lines[1], ' 11/100 ' }
    assert tmux.resize(width: 120)
    tmux.until { |lines| assert_includes lines[1], ' 3/100 ' }
    tmux.send_keys :Space
    tmux.until { |lines| assert_includes lines[1], ' 100/100 ' }
  end

  def test_change_preview_window_fixed_header_at_top
    tmux.send_keys "seq 5 | #{FZF} --preview 'seq 100' --bind 'space:change-preview-window(~2|~0),j:preview-down'", :Enter
    tmux.until { |lines| assert_includes lines[1], ' 1/100 ' }
    tmux.send_keys :Space
    tmux.until { |lines| assert_includes lines[1], ' 3/100 ' }
    tmux.send_keys :Space
    tmux.until { |lines| assert_includes lines[1], ' 1/100 ' }
    tmux.send_keys :Space, :j
    tmux.until { |lines| assert_includes lines[1], ' 4/100 ' }
    tmux.send_keys :Space
    tmux.until { |lines| assert_includes lines[1], ' 4/100 ' }
  end

  def test_preview_offset_survives_header_change
    tmux.send_keys "seq 5 | #{FZF} --preview 'seq 100' --preview-window '+11' " \
                   "--bind 'space:change-preview-window(~12|~0)'", :Enter
    tmux.until { |lines| assert_includes lines[1], ' 11/100 ' }
    tmux.send_keys :Space
    tmux.until { |lines| assert_includes lines[1], ' 13/100 ' }
    tmux.send_keys :Space
    tmux.until { |lines| assert_includes lines[1], ' 11/100 ' }
  end

  def test_resize_preserves_offset_at_fixed_header
    assert tmux.resize(width: 120, height: 24)
    tmux.send_keys "seq 5 | #{FZF} --preview 'seq 100' --preview-window 'right,50%,+11,<50(left,40%,~10)'", :Enter
    tmux.until { |lines| assert_includes lines[1], '│ 11 ' }
    assert tmux.resize(width: 80)
    tmux.until { |lines| assert_includes lines[11], '│ 11 ' }
    assert tmux.resize(width: 120)
    tmux.until { |lines| assert_includes lines[1], '│ 11 ' }
  end

  def test_preview_top_survives_header_change
    tmux.send_keys "seq 5 | #{FZF} --preview 'seq 100' --preview-window '~2,+51' " \
                   "--bind 't:preview-top,space:change-preview-window(~0|~3)'", :Enter
    tmux.until { |lines| assert_includes lines[1], ' 51/100 ' }
    tmux.send_keys :t
    tmux.until { |lines| assert_includes lines[1], ' 3/100 ' }
    tmux.send_keys :Space
    tmux.until { |lines| assert_includes lines[1], ' 1/100 ' }
    tmux.send_keys :Space
    tmux.until { |lines| assert_includes lines[1], ' 4/100 ' }
  end

  def test_preview_header_removed_at_zero
    tmux.send_keys "seq 5 | #{FZF} --preview 'seq 100' --preview-window '~3' " \
                   "--bind 'space:change-preview-window(0|50%,~0)'", :Enter
    tmux.until { |lines| assert_includes lines[1], ' 4/100 ' }
    tmux.send_keys :Space
    tmux.until { |lines| assert_equal '>', lines.last }
    tmux.send_keys :Space
    tmux.until { |lines| assert_includes lines[1], ' 1/100 ' }
  end

  def test_drag_respects_hidden_alternative_on_resize
    assert tmux.resize(width: 80, height: 24)
    tmux.send_keys "seq 100 | #{FZF} --preview 'echo PREVIEW' --preview-border rounded " \
                   "--preview-window 'right,50%,<30(down,40%,hidden)'", :Enter
    tmux.until { |lines| assert_equal 40, lines.first&.index('╭') }
    tmux.drag(41, 8, 47, 8)
    tmux.until { |lines| assert_equal 46, lines.first&.index('╭') }
    assert tmux.resize(width: 50)
    tmux.until { |lines| assert_equal '>', lines.last }
    assert tmux.resize(width: 80)
    tmux.until { |lines| assert_equal 46, lines.first&.index('╭') }
  end

  def test_resize_from_zero_height_alternative
    assert tmux.resize(width: 50, height: 24)
    tmux.send_keys "seq 100 | #{FZF} --preview 'echo PREVIEW' --preview-window 'right,50%,<30(down,0)'", :Enter
    tmux.until do |lines|
      assert_equal 100, lines.match_count
      assert_equal '>', lines.last
    end
    assert tmux.resize(width: 80)
    tmux.until { |lines| assert_includes lines[1], 'PREVIEW' }
  end

  def test_resize_preserves_background_preview_and_offset
    assert tmux.resize(width: 80, height: 24)
    preview = "echo {} >> #{tempname}; seq 100"
    tmux.send_keys "seq 5 | #{FZF} --preview '#{preview}' --preview-window 'right,50%,+51,<50(0)' --bind j:preview-down", :Enter
    wait { assert_path_exists tempname }
    assert tmux.resize(width: 120)
    tmux.until { |lines| assert_includes lines[1], ' 51/100 ' }
    tmux.send_keys :j
    tmux.until { |lines| assert_includes lines[1], ' 52/100 ' }
    assert tmux.resize(width: 80)
    tmux.until { |lines| assert_equal '>', lines.last }
    assert tmux.resize(width: 120)
    tmux.until { |lines| assert_includes lines[1], ' 52/100 ' }
    assert_equal %w[1], File.readlines(tempname, chomp: true)
  end

  def check_one_off_preview_at_zero(alternative, initial)
    assert tmux.resize(width: 80, height: 12)
    FileUtils.touch(tempname)
    tmux.send_keys "seq 3 | #{FZF} --sync --preview 'echo {} >> #{tempname}; echo DEFAULT-{}' " \
                   "--preview-window 'down,9,hidden,<10(#{alternative})' " \
                   "--bind 'p:preview(echo ONCE >> #{tempname}),h:hide-input'", :Enter
    tmux.until { |lines| assert_equal 3, lines.match_count }
    wait { assert_equal initial, File.readlines(tempname, chomp: true) }
    tmux.send_keys :p
    wait { assert_equal initial + %w[ONCE], File.readlines(tempname, chomp: true) }
    tmux.send_keys :Up
    wait { assert_equal initial + %w[ONCE 2], File.readlines(tempname, chomp: true) }

    # Hiding the input frees enough rows for the hidden primary layout.
    tmux.send_keys :h
    tmux.until { |lines| assert_equal ['  3', '> 2', '  1'], lines.last(3) }
  end

  def test_one_off_preview_at_zero_respects_hidden_layout
    check_one_off_preview_at_zero('right,0', %w[1])
  end

  def test_default_preview_after_revealing_hidden_alternative
    check_one_off_preview_at_zero('right,0,hidden', [])
  end

  def test_resize_after_default_preview_replaces_one_off
    assert tmux.resize(width: 80, height: 24)
    tmux.send_keys "seq 3 | #{FZF} --preview 'echo DEFAULT-{}' " \
                   "--preview-window 'right,50%,hidden,<50(down,40%,hidden)' --bind 'p:preview(echo ONCE)'", :Enter
    tmux.until { |lines| assert_includes lines, '> 1' }
    tmux.send_keys :p
    tmux.until { |lines| assert lines.any_include?('ONCE') }
    tmux.send_keys :Up
    tmux.until { |lines| assert lines.any_include?('DEFAULT-2') }
    assert tmux.resize(width: 120)
    tmux.until { |lines| assert_equal '> 2', lines[-4] }
    assert tmux.resize(width: 80)
    tmux.until { |lines| assert lines.any_include?('DEFAULT-2') }
  end

  def test_resize_from_hidden_to_zero_height_alternative
    assert tmux.resize(width: 120, height: 24)
    tmux.send_keys "seq 5 | #{FZF} --preview 'echo {} >> #{tempname}' --preview-window 'right,50%,hidden,<50(down,0)'", :Enter
    tmux.until { |lines| assert_includes lines, '> 1' }
    refute_path_exists tempname
    assert tmux.resize(width: 80)
    wait do
      assert_path_exists tempname
      assert_equal %w[1], File.readlines(tempname, chomp: true)
    end
    tmux.send_keys :Up
    wait { assert_equal %w[1 2], File.readlines(tempname, chomp: true) }
  end

  def test_hidden_alternative_preview_with_inline_footer
    assert tmux.resize(width: 80, height: 10)
    tmux.send_keys "seq 100 | #{FZF} --reverse --list-border --header HEAD --footer FOOT --footer-border inline " \
                   "--preview 'echo PREVIEW' --preview-window 'right,40%,<40(down,40%,hidden)' --bind space:toggle-preview", :Enter
    tmux.until { |lines| assert_includes lines[-2], 'FOOT' }
    tmux.send_keys :Space
    tmux.until { |lines| assert_includes lines[-3], 'PREVIEW' }
    tmux.send_keys :Space
    tmux.until { |lines| assert_includes lines[-2], 'FOOT' }
  end

  def test_next_preview_with_header_lines_first
    tmux.send_keys "seq 100 | #{FZF} --reverse --list-border --header-first --header-lines 2 " \
                   "--footer FOOT --footer-border inline --preview 'echo PREVIEW' --preview-window next,90%", :Enter
    tmux.until do |lines|
      assert_equal %w[1 2], lines.take(2).map(&:strip)
      assert_includes lines[2], '>'
      assert_includes lines[5], 'PREVIEW'
      assert_includes lines[-4], '> 3 '
      assert_includes lines[-2], 'FOOT'
    end
  end

  def test_next_preview_with_header_first_without_input
    tmux.send_keys "seq 100 | #{FZF} --no-input --header HEAD --header-first --list-border " \
                   "--footer FOOT --footer-border inline --preview 'echo PREVIEW' --preview-window next,90%", :Enter
    tmux.until do |lines|
      assert_includes lines[1], 'FOOT'
      assert_includes lines[3], '> 1 '
      assert_includes lines[6], 'PREVIEW'
      assert_equal 'HEAD', lines.last.strip
    end
  end

  def test_one_off_preview_reveals_hidden_next
    # The preview border replaces the input separator, leaving one result row.
    assert tmux.resize(width: 80, height: 7)
    tmux.send_keys "seq 5 | #{FZF} --info hidden --list-border --preview 'echo {}' " \
                   "--preview-window next,1,hidden --bind 'space:preview(echo ONCE-{})'", :Enter
    tmux.until { |lines| assert lines.any_include?('> 1') }
    tmux.send_keys :Space
    tmux.until do |lines|
      assert_includes lines[4], 'ONCE-1'
      assert_includes lines[1], '> 1'
    end
  end

  def test_one_off_preview_rechecks_next_threshold
    # Removing the separator lets the primary preview reach four rows.
    assert tmux.resize(width: 80, height: 8)
    tmux.send_keys "seq 5 | #{FZF} --info hidden --list-border --preview 'echo {}' " \
                   "--preview-window 'next,99%,<4(next,1,hidden)' --bind 'space:preview(echo FIRST; echo SECOND)'", :Enter
    tmux.until { |lines| assert_includes lines[4], '> 1' }
    tmux.send_keys :Space
    tmux.until do |lines|
      assert_includes lines[5], 'SECOND'
      assert_includes lines[1], '> 1'
    end
  end

  def test_hide_preview_at_next_threshold
    assert tmux.resize(width: 80, height: 8)
    tmux.send_keys "seq 4 | #{FZF} --sync --info hidden --list-border --preview 'echo {} >> #{tempname}; echo ITEM-{}; echo SECOND' " \
                   "--preview-window 'next,99%,<4(next,1)' --bind 'h:hide-preview,t:toggle-preview,c:close,s:show-preview'", :Enter
    tmux.until { |lines| assert_includes lines[5], 'SECOND' }
    # Restoring the input separator costs one row but must not switch layouts.
    %i[h t c].each_with_index do |key, i|
      tmux.send_keys key, :Up
      tmux.until do |lines|
        assert lines.any_include?("> #{i + 2}")
        assert_includes lines[4], ' 1 '
        refute lines.any_include?('ITEM-')
      end
      tmux.send_keys :s
      tmux.until do |lines|
        assert_includes lines[4], "ITEM-#{i + 2}"
        assert_includes lines[5], 'SECOND'
      end
    end
    assert_equal %w[1 2 3 4], File.readlines(tempname, chomp: true)
  end

  def test_hidden_next_preview_keeps_primary_layout
    assert tmux.resize(width: 80, height: 8)
    tmux.send_keys "seq 5 | #{FZF} --info hidden --list-border --preview 'echo ITEM-{}; echo SECOND' " \
                   "--preview-window 'next,99%,<4(next,1)' --bind 'h:hide-preview+hide-input,s:show-input,r:change-preview-window()'", :Enter
    tmux.until { |lines| assert_includes lines[5], 'SECOND' }
    tmux.send_keys :h
    tmux.until { |lines| assert_includes lines[-2], '> 1' }
    tmux.send_keys :s
    tmux.until { |lines| assert_includes lines[4], '> 1' }
    assert tmux.resize(height: 9)
    tmux.until { |lines| assert_includes lines[5], '> 1' }

    # The alternative is still visible at its own size.
    assert tmux.resize(height: 7)
    tmux.until { |lines| assert_includes lines[4], 'ITEM-1' }
    assert tmux.resize(height: 8)
    tmux.until { |lines| assert_includes lines[4], '> 1' }
    tmux.send_keys :r
    tmux.until { |lines| assert_includes lines[5], 'SECOND' }
  end

  def test_show_hidden_next_alternative_after_hiding_primary
    assert tmux.resize(width: 80, height: 9)
    tmux.send_keys "seq 5 | #{FZF} --info hidden --list-border --preview 'echo ITEM-{}; echo SECOND' " \
                   "--preview-window 'next,99%,<4(next,1,hidden)' --bind 'h:hide-preview,s:show-preview,p:preview(echo ONCE)'", :Enter
    tmux.until { |lines| assert_includes lines[5], 'SECOND' }
    tmux.send_keys :h
    tmux.until { |lines| assert_includes lines[5], '> 1' }
    assert tmux.resize(height: 8)
    tmux.until { |lines| assert_includes lines[4], '> 1' }

    # Revealing the alternative must not switch back to the hidden primary.
    tmux.send_keys :p
    tmux.until { |lines| assert_includes lines[4], 'ONCE' }
    tmux.send_keys :h
    tmux.until { |lines| assert_includes lines[4], '> 1' }
    tmux.send_keys :s
    tmux.until { |lines| assert_includes lines[4], 'ITEM-1' }
  end

  def test_zero_height_preview_action_with_inline_footer
    assert tmux.resize(width: 80, height: 8)
    tmux.send_keys "seq 100 | #{FZF} --list-border --footer FOOT --footer-border inline " \
                   "--preview-window down,0 --bind 'space:preview(echo {})+change-prompt(DONE)'", :Enter
    tmux.until { |lines| assert_includes lines[1], 'FOOT' }
    tmux.send_keys :Space
    tmux.until do |lines|
      assert_includes lines[-2], 'DONE'
      assert_includes lines[1], 'FOOT'
    end
  end

  def test_vertical_preview_with_oversized_embedded_header
    assert tmux.resize(width: 80, height: 24)
    tmux.send_keys "seq 100 | #{FZF} --header \"$(seq 30 | sed s/^/H/)\" " \
                   "--preview 'seq 100' --preview-window up,50% " \
                   "--bind 'space:change-preview-window(up,50%,<6(right,50%))+change-prompt(READY)'", :Enter
    check_preview = proc do |lines|
      assert_match(/^│ 10 /, lines[10])
      assert_equal '  H21', lines[12]
      assert_equal '  H30', lines[-3]
    end
    tmux.until(&check_preview)
    tmux.send_keys :Space
    tmux.until do |lines|
      assert_equal 'READY', lines.last
      check_preview.call(lines)
    end
  end

  def test_vertical_preview_with_embedded_header_lines_at_limit
    assert tmux.resize(width: 80, height: 24)
    tmux.send_keys "seq 19 | #{FZF} --header-lines 19 --preview 'seq 100' --preview-window down,50% " \
                   "--bind 'space:reload-sync(seq 100)'", :Enter
    # All 19 header lines fit if there is no result row.
    tmux.until do |lines|
      assert_equal '  19', lines.first
      assert_includes lines[-2], '│ 1 '
    end
    # Even a one-row preview would leave no room for item 20.
    tmux.send_keys :Space
    tmux.until { |lines| assert_includes lines[-2], '│ 10 ' }
    # One more row lets the whole header and the first item fit.
    assert tmux.resize(height: 25)
    tmux.until do |lines|
      assert_equal '> 20', lines.first
      assert_equal '  19', lines[1]
      assert_includes lines[-2], '│ 1 '
    end
  end

  def test_oversized_embedded_header_keeps_margins
    assert tmux.resize(width: 80, height: 24)
    tmux.send_keys "seq 100 | #{FZF} --header \"$(seq 30 | sed s/^/H/)\" --margin 3,0", :Enter
    tmux.until do |lines|
      assert_equal '  H15', lines[3]
      assert_equal 21, lines.length
      assert_equal '>', lines.last
    end
  end

  def test_oversized_embedded_header_keeps_padding_at_preview_threshold
    assert tmux.resize(width: 80, height: 24)
    tmux.send_keys "seq 100 | #{FZF} --header-lines 30 --padding 3,0 --preview 'seq 100' " \
                   "--preview-window 'up,50%,<10(right,50%)'", :Enter
    # The 18 rows inside the padding give the primary preview only 9 rows.
    tmux.until do |lines|
      assert_equal 21, lines.length
      assert_match(/^  15 +│ 1 /, lines[4])
    end
  end

  def test_hidden_preview_releases_space_for_embedded_header
    assert tmux.resize(width: 80, height: 24)
    tmux.send_keys "seq 100 | #{FZF} --header-lines 19 --margin 3,0 --preview 'echo PREVIEW' " \
                   "--preview-window up,50%,hidden --bind 'space:preview(echo ONCE),h:hide-preview'", :Enter
    check_hidden = proc do |lines|
      assert_equal '> 20', lines[1]
      assert_equal 23, lines.length
    end
    tmux.until(&check_hidden)
    tmux.send_keys :Space
    tmux.until { |lines| assert_match(/^│ ONCE/, lines[4]) }
    tmux.send_keys :h
    tmux.until(&check_hidden)
  end

  def test_reload_restores_preview_margins_after_header_only_input
    assert tmux.resize(width: 80, height: 24)
    tmux.send_keys "seq 19 | #{FZF} --header-lines 19 --margin 3,0 --preview 'echo PREVIEW' " \
                   "--preview-window 'up,50%,<6(right,50%)' --bind 'space:reload-sync(seq 20)'", :Enter
    # The primary layout wins with a result row reserved. Without a result,
    # the full header fits below a one-row preview.
    tmux.until do |lines|
      assert_match(/^│ PREVIEW/, lines[1])
      assert_equal '  19', lines[3]
    end
    # The header and the result no longer fit above the input. Restore the
    # margins and clear the old preview and prompt from them.
    tmux.send_keys :Space
    tmux.until do |lines|
      assert_equal ['', '', ''], lines.first(3)
      assert_match(/^│ PREVIEW/, lines[4])
      assert_equal 21, lines.length
      assert_includes lines[-2], '1/1'
    end
  end

  def test_trigger_preview_uses_changed_window_size
    tmux.send_keys "seq 2 | #{FZF} --sync --bind 'space:trigger(x)+change-preview-window(up,3)," \
                   "x:preview(echo rows=$FZF_PREVIEW_LINES)'", :Enter
    tmux.until { |lines| assert_equal 2, lines.match_count }
    tmux.send_keys :Space
    tmux.until { |lines| assert_match(/^│ rows=3 /, lines[1]) }
  end

  def test_hide_preview_with_nested_wait
    assert tmux.resize(width: 80, height: 8)
    tmux.send_keys ": | #{FZF} --sync --preview 'echo PREVIEW' --preview-window 'up,99%,<6(right,50%)' " \
                   "--bind 'space:trigger(x)+hide-preview,x:reload-sync(seq 1)+wait,r:reload-sync(:)+wait+show-preview'", :Enter
    # Reserving a result leaves five rows for the upper preview, so the
    # right layout should apply even when the input is empty.
    check_empty = proc do |lines|
      assert_includes lines[-2], '0/0'
      assert_match(/^ +│ PREVIEW/, lines[1])
    end
    tmux.until(&check_empty)
    tmux.send_keys :Space
    tmux.until do |lines|
      assert_equal 1, lines.match_count
      assert_equal '> 1', lines[-3]
      refute lines.any_include?('PREVIEW')
    end
    tmux.send_keys :r
    tmux.until(&check_empty)
  end

  def test_show_preview_on_one_with_hidden_alternative
    assert tmux.resize(width: 80, height: 8)
    tmux.send_keys ": | #{FZF} --sync --preview 'echo PREVIEW' --preview-window 'up,99%,<6(right,50%,hidden)' " \
                   "--bind 'space:reload-sync(seq 1),one:show-preview'", :Enter
    tmux.until do |lines|
      assert_includes lines[-2], '0/0'
      refute lines.any_include?('PREVIEW')
    end
    tmux.send_keys :Space
    tmux.until do |lines|
      assert_equal 1, lines.match_count
      assert_match(/^ +│ PREVIEW/, lines[1])
    end
  end

  def test_refresh_preview_after_wait_and_on_zero
    assert tmux.resize(width: 80, height: 8)
    tmux.send_keys "seq 3 | #{FZF} --sync --header-lines 3 --preview 'echo lines=$FZF_PREVIEW_LINES' " \
                   "--preview-window 'up,50%,<4(right,50%)' " \
                   "--bind 'a:reload-sync(seq 4)+wait+refresh-preview,b:reload-sync(seq 3),zero:refresh-preview'", :Enter
    # All three header lines fit only when the input has no results.
    # In that case the upper preview gives up one row to fit the header.
    check_empty = proc do |lines|
      assert_equal 0, lines.match_count
      assert_match(/^│ lines=1 /, lines[1])
    end
    tmux.until(&check_empty)
    tmux.send_keys :a
    tmux.until do |lines|
      assert_equal 1, lines.match_count
      assert_match(/^│ lines=2/, lines[1])
    end
    tmux.send_keys :b
    tmux.until(&check_empty)
  end

  def test_hidden_vertical_preview_with_embedded_header_and_footer
    assert tmux.resize(width: 80, height: 24)
    tmux.send_keys "seq 100 | #{FZF} --header-lines 19 --footer \"$(seq 4)\" " \
                   "--preview 'seq 100' --preview-window down,50%,hidden", :Enter
    tmux.until do |lines|
      assert_includes lines, '> 20'
      assert_includes lines, '  19'
    end
  end

  def test_vertical_preview_with_embedded_header_and_inline_footer
    assert tmux.resize(width: 80, height: 24)
    tmux.send_keys "seq 100 | #{FZF} --reverse --list-border --header HEAD --header-lines 1 " \
                   "--footer FOOT --footer-border inline --preview 'echo PREVIEW' --preview-window down,90% " \
                   "--bind 'space:toggle-header,h:change-header(),l:change-header-lines(2)'", :Enter
    check_layout = proc do |lines|
      assert_includes lines[3], 'HEAD'
      assert_includes lines[4], ' 1 '
      assert_includes lines[5], '> 2 '
      assert_includes lines[7], 'FOOT'
    end
    tmux.until(&check_layout)
    tmux.send_keys :Space
    tmux.until { |lines| assert_includes lines[5], 'FOOT' }
    tmux.send_keys :Space
    tmux.until(&check_layout)
    tmux.send_keys :h
    tmux.until do |lines|
      assert_includes lines[4], '> 2 '
      assert_includes lines[6], 'FOOT'
    end
    tmux.send_keys :l
    tmux.until do |lines|
      assert_includes lines[5], '> 3 '
      assert_includes lines[7], 'FOOT'
    end
  end

  def test_vertical_preview_with_inline_sections
    assert tmux.resize(width: 120, height: 40)
    tmux.send_keys "seq 100 | #{FZF} --reverse --style full:rounded " \
                   "--header $'HEADER 1\\nHEADER 2' --header-border inline " \
                   "--footer $'FOOTER 1\\nFOOTER 2' --footer-border inline " \
                   "--preview 'seq 100' --preview-label PREVIEW --preview-window down,90% " \
                   "--bind 'space:change-preview-window(down,40%)'", :Enter
    check_layout = proc do |lines|
      assert_match(/^│ +HEADER 1 +│$/, lines[4])
      assert_match(/^│ +HEADER 2 +│$/, lines[5])
      assert lines[6].start_with?('├')
      assert_includes lines[7], ' 1 '
      assert lines[8].start_with?('├')
      assert_match(/^│ +FOOTER 1 +│$/, lines[9])
      assert_match(/^│ +FOOTER 2 +│$/, lines[10])
      assert lines[11].start_with?('╰')
      assert_includes lines[12], 'PREVIEW'
    end
    tmux.until(&check_layout)

    # Dragging a smaller preview up to the input should hit the same limit.
    tmux.send_keys :Space
    tmux.until { |lines| assert_includes lines[24], 'PREVIEW' }
    tmux.drag(60, 25, 60, 4)
    tmux.until(&check_layout)
  end

  def test_one_off_preview_after_hiding_input
    assert tmux.resize(width: 80, height: 10)
    tmux.send_keys "seq 5 | #{FZF} --preview 'echo {} >> #{tempname}; echo DEFAULT-{}' " \
                   "--preview-window 'down,90%,<8(hidden)' " \
                   "--bind 'space:hide-input+preview(echo ONCE-{}),t:toggle-input'", :Enter
    tmux.until { |lines| assert_equal 5, lines.match_count }
    # Hiding the input switches from the hidden alternative to the primary layout.
    tmux.send_keys :Space
    tmux.until { |lines| assert lines.any_include?('ONCE-1') }
    tmux.send_keys :Up
    tmux.until { |lines| assert lines.any_include?('DEFAULT-2') }
    assert_equal %w[2], File.readlines(tempname, chomp: true)
    tmux.send_keys :t
    tmux.until { |lines| assert_equal 5, lines.match_count }
    tmux.send_keys :t
    tmux.until { |lines| assert lines.any_include?('DEFAULT-2') }
    wait { assert_equal %w[2 2], File.readlines(tempname, chomp: true) }
  end

  def test_one_off_preview_after_changing_query
    # Even a one-off command using {*} should survive the new result if focus stays put.
    tmux.send_keys "seq 5 | #{FZF} --preview 'echo DEFAULT-{}-{q} | tee -a #{tempname}' " \
                   "--bind 'a:change-query(1)+refresh-preview+preview(echo ONCE-{}-{q} {*}),b:clear-query+refresh-preview," \
                   "c:change-query(2)+preview(echo ONCE-{}-{q})'", :Enter
    tmux.until { |lines| assert lines.any_include?('DEFAULT-1-') }
    tmux.send_keys :a
    tmux.until do |lines|
      assert_equal 1, lines.match_count
      assert lines.any_include?('ONCE-1-1 1 2 3 4 5')
    end
    tmux.send_keys :b
    tmux.until do |lines|
      assert_equal 5, lines.match_count
      assert lines.any_include?('DEFAULT-1-')
    end
    # When the search moves focus, the new item needs its own preview.
    tmux.send_keys :c
    tmux.until { |lines| assert lines.any_include?('DEFAULT-2-2') }
    assert_equal %w[DEFAULT-1- DEFAULT-1- DEFAULT-2-2], File.readlines(tempname, chomp: true)
  end

  def test_vertical_preview_reserves_list_after_removing_inline_footer
    assert tmux.resize(width: 80, height: 12)
    tmux.send_keys "seq 5 | #{FZF} --list-border --header HEAD --footer FOOT --footer-border inline " \
                   "--preview 'seq 100' --preview-window down,90% " \
                   "--bind 'space:change-footer()+preview-bottom,b:change-preview-window(up,90%,border-none)+preview-bottom'", :Enter
    tmux.until { |lines| assert_includes lines[3], '> 1 ' }
    tmux.send_keys :Space
    tmux.until do |lines|
      assert_includes lines[1], '> 1 '
      assert_includes lines[2], ' HEAD '
      assert_includes lines[-2], ' 100 '
    end
    tmux.send_keys :b
    tmux.until do |lines|
      assert_equal '100', lines[5].strip
      assert_includes lines[7], '> 1 '
      assert_includes lines[8], ' HEAD '
    end
  end

  def test_toggle_preview_with_oversized_header_lines
    assert tmux.resize(width: 80, height: 10)
    tmux.send_keys "seq 20 | #{FZF} --header-lines 8 --header-lines-border " \
                   "--preview 'echo P-{}' --preview-window down --bind space:toggle-preview", :Enter
    with_preview = proc do |lines|
      assert_includes lines.first, '> 9'
      assert_includes lines[-2], 'P-9'
    end
    tmux.until(&with_preview)
    tmux.send_keys :Space
    tmux.until do |lines|
      assert_equal '>', lines.last
      assert_includes lines.first, '> 9'
    end
    tmux.send_keys :Space
    tmux.until(&with_preview)
  end

  def test_toggle_input_restores_list_with_inline_header
    assert tmux.resize(width: 80, height: 24)
    tmux.send_keys "seq 5 | #{FZF} --list-border --header HEAD --header-border inline " \
                   "--preview 'seq 100' --preview-window down,90% --bind space:toggle-input", :Enter
    check_layout = proc do |lines|
      assert_includes lines[1], '> 1 '
      assert_includes lines[3], ' HEAD '
      assert_includes lines[5], '5/5'
      assert_includes lines[-2], ' 15 '
    end
    tmux.until(&check_layout)
    tmux.send_keys :Space
    tmux.until { |lines| assert_includes lines[-2], ' 17 ' }
    tmux.send_keys :Space
    tmux.until(&check_layout)
  end

  def test_preview_bottom_after_inline_section_change
    assert tmux.resize(width: 80, height: 24)
    tmux.send_keys "seq 5 | #{FZF} --list-border --footer-border inline --header-border inline " \
                   "--preview 'seq 100' --preview-window down,90% " \
                   "--bind 'f:change-footer(FOOT)+preview-bottom,h:change-header(HEAD)+preview-bottom,r:hide-header+preview-bottom'", :Enter
    tmux.until { |lines| assert_includes lines[-2], ' 17 ' }
    tmux.send_keys :f
    tmux.until do |lines|
      assert_includes lines[1], ' FOOT '
      assert_includes lines[-2], ' 100 '
    end
    tmux.send_keys :h
    tmux.until do |lines|
      assert lines.any_include?(' HEAD ')
      assert_includes lines[-2], ' 100 '
    end
    tmux.send_keys :r
    tmux.until do |lines|
      refute lines.any_include?(' HEAD ')
      assert_includes lines[-2], ' 100 '
    end
  end

  def test_alternative_preview_adjusts_margins_on_resize
    assert tmux.resize(width: 80, height: 12)
    tmux.send_keys "seq 5 | #{FZF} --margin 4,0 --preview 'echo P-{}' " \
                   "--preview-window 'right,40%,<40(down,50%)'", :Enter
    check_down = proc do |lines|
      assert_includes lines[3], '> 1'
      assert_includes lines[4], '5/5'
      assert_includes lines[7], 'P-1'
    end
    tmux.until(&check_down)
    assert tmux.resize(width: 120)
    tmux.until do |lines|
      assert_includes lines[5], '> 1'
      assert_includes lines[5], 'P-1'
    end
    assert tmux.resize(width: 80)
    tmux.until(&check_down)
  end

  def test_one_off_preview_adjusts_padding_only_when_visible
    assert tmux.resize(width: 80, height: 12)
    tmux.send_keys "seq 5 | #{FZF} --padding 4,0 --preview-window down,0 " \
                   "--bind 'a:preview(echo P-{}),b:change-preview-window(50%|0)'", :Enter
    tmux.until { |lines| assert_includes lines[5], '> 1' }
    tmux.send_keys :a, :b
    tmux.until do |lines|
      assert_includes lines[3], '> 1'
      assert_includes lines[7], 'P-1'
    end
    tmux.send_keys :b
    tmux.until do |lines|
      assert_includes lines[5], '> 1'
      assert_equal '>', lines.last
    end
  end

  def test_alternative_preview_with_adaptive_height
    assert tmux.resize(width: 80, height: 24)
    tmux.send_keys "seq 5 | #{FZF} --height '~12' --preview 'echo P-{}' " \
                   "--preview-window 'right,40%,<40(down,50%)'", :Enter
    check_down = proc do |lines|
      # Six rows each for the list (including input) and preview.
      assert_includes lines, '  4'
      assert_includes lines[-9], '> 1'
      assert_includes lines[-5], 'P-1'
    end
    tmux.until(&check_down)
    assert tmux.resize(width: 120)
    tmux.until do |lines|
      assert_includes lines[-7], '  5 '
      assert_includes lines[-6], 'P-1'
    end
    assert tmux.resize(width: 80)
    tmux.until(&check_down)
  end

  def test_adaptive_height_preserves_output_when_preview_moves_down
    assert tmux.resize(width: 80, height: 24)
    # Start at the bottom. Leave enough right margin to avoid reflow on resize.
    tmux.send_keys "seq 48; seq 5 | #{FZF} --height '~14' --margin 0,4 --preview 'echo P-{}' " \
                   "--preview-window 'right,40%,<28(down,50%)'", :Enter
    tmux.until do |lines|
      assert_equal '48', lines[-8]
      assert_includes lines[-6], 'P-1'
    end
    assert tmux.resize(width: 77)
    tmux.until { |lines| assert_includes lines[-8], '>' }
    tmux.send_keys 'C-c'
    tmux.until { |lines| assert_equal '48', lines.last }
  end

  def test_adaptive_height_with_preview_borders_and_padding
    tmux.send_keys "seq 5 | #{FZF} --height '~12' --style full --padding 2 " \
                   "--preview 'echo P-{} lines=$FZF_LINES' --preview-window down", :Enter
    tmux.until do |lines|
      # One row of padding on each side leaves ten rows for the windows.
      assert_includes lines[-9], '> 1 '
      assert_includes lines[-3], ' P-1 lines=10 '
    end
  end

  def test_adaptive_height_recomputes_preview_margins
    assert tmux.resize(width: 80, height: 24)
    tmux.send_keys "seq 3 | #{FZF} --height '~13' --margin 4,0 --preview 'echo P-{}' " \
                   "--preview-window 'right,40%,<40(down,50%)'", :Enter
    tmux.until { |lines| assert_includes lines[-2], 'P-1' }
    assert tmux.resize(width: 120)
    tmux.until do |lines|
      assert_includes lines[-5], '  3 '
      assert_includes lines[-4], 'P-1'
      assert_includes lines[-3], '> 1 '
    end
    assert tmux.resize(width: 80)
    tmux.until { |lines| assert_includes lines[-2], 'P-1' }
  end

  def test_adaptive_height_after_empty_input_reload
    tmux.send_keys ": | #{FZF} --sync --height '~8' --header H --margin 1,0 --preview 'echo PREVIEW' " \
                   "--preview-window 'up,50%,<4(right,50%)' --bind 'space:reload-sync(seq 1)'", :Enter
    tmux.until { |lines| assert_match(/^│ PREVIEW/, lines[-5]) }
    tmux.send_keys :Space
    tmux.until { |lines| assert_equal 1, lines.match_count }
    # A full redraw should keep the original eight rows. Type a query
    # to distinguish the redrawn prompt from the previous frame.
    tmux.send_keys 'C-l', '1'
    tmux.until do |lines|
      assert_equal '> 1', lines.last
      assert_match(/^│ PREVIEW/, lines[-7])
    end
  end

  def test_adaptive_height_crosses_vertical_preview_threshold
    assert tmux.resize(width: 80, height: 24)
    tmux.send_keys "seq 1 | #{FZF} --height '~100%' --preview 'echo lines=$FZF_LINES' " \
                   "--preview-window 'down,50%,<4(up,90%)'", :Enter
    # At eight rows the primary preview reaches its four-row threshold.
    tmux.until do |lines|
      assert_includes lines[-7], '> 1'
      assert_includes lines[-3], 'lines=8 '
    end
  end

  def test_toggle_alternative_preview_window
    tmux.send_keys "seq 10 | #{FZF} --bind space:toggle-preview --preview-window '<100000(hidden,up,border-none)' --preview 'echo /{}/{}/'", :Enter
    tmux.until { |lines| assert_equal 10, lines.match_count }
    tmux.until { |lines| refute_includes lines, '/1/1/' }
    tmux.send_keys :Space
    tmux.until { |lines| assert_includes lines, '/1/1/' }
  end

  def test_change_preview_window_during_wait
    actions = "change-preview-window(left)+reload-sync(cat #{FIFONAME})+change-query(2)+wait+last"
    tmux.send_keys "seq 3 | #{FZF} --preview 'echo {} >> #{tempname}; echo item={}' --bind 'space:#{actions}'", :Enter
    tmux.until { |lines| assert_includes lines[1], ' item=1 ' }
    tmux.send_keys :Space
    tmux.until do |lines|
      assert_includes lines[-2], '1/3 (..)'
      assert_includes lines[-3], '│ > 1'
    end
    File.write(FIFONAME, "200\n205\n")
    tmux.until { |lines| assert_includes lines[1], ' item=205 ' }
    assert_equal %w[1 205], File.readlines(tempname, chomp: true)
  end

  def reveal_preview_during_wait(actions, count)
    assert tmux.resize(width: 80, height: 24)
    tmux.send_keys "seq 3 | #{FZF} --preview 'echo {} >> #{tempname}; echo item={}' --preview-window 'right,50%,<50(hidden)' --bind 'space:#{actions}'", :Enter
    tmux.until { |lines| assert_includes lines, '> 1' }
    tmux.send_keys :Space
    tmux.until { |lines| assert lines.any_include?("#{count}/3 (..)") }
    assert tmux.resize(width: 130, height: 24)
    tmux.until { |lines| assert_includes lines[1], '│' }
  end

  def test_preview_resize_during_wait
    reveal_preview_during_wait("reload-sync(cat #{FIFONAME})+change-query(2)+wait+last", 1)
    File.write(FIFONAME, "200\n205\n")
    tmux.until { |lines| assert_includes lines[1], ' item=205 ' }
    # Opening the preview must not run the command on the intermediate match (2).
    assert_equal %w[205], File.readlines(tempname, chomp: true)
  end

  def test_preview_resize_during_wait_cancel
    reveal_preview_during_wait('reload-sync(sleep 5)+wait', 3)
    # Cancelling the wait should populate the window even though focus is unchanged.
    tmux.send_keys 'C-c'
    tmux.until { |lines| assert_includes lines[1], ' item=1 ' }
  end

  def test_alternative_preview_window_opts
    tmux.send_keys "seq 10 | #{FZF} --preview-border rounded --preview-window '~5,2,+0,<100000(~0,+100,wrap,noinfo)' --preview 'seq 1000'", :Enter
    tmux.until { |lines| assert_equal 10, lines.match_count }
    tmux.until do |lines|
      assert_equal ['╭────╮', '│ 10 │', '│ ↳  │', '│ 10 │', '│ ↳  │'], lines.take(5).map(&:strip)
    end
  end

  def test_preview_window_width_exception
    tmux.send_keys "seq 10 | #{FZF} --scrollbar --preview-window border-left --border --preview 'seq 1000'", :Enter
    tmux.until do |lines|
      assert lines[1]&.end_with?(' 1/1000││')
    end
  end

  def test_change_preview_border_clears_scrollbar_in_padding
    tmux.send_keys "seq 5 | #{FZF} --border --padding 1 --scrollbar '#' --preview 'seq 100' " \
                   "--preview-window right,border-none --bind 'space:change-preview-window(border-rounded)'", :Enter
    tmux.until { |lines| assert_includes lines[2], '1/100# │' }
    tmux.send_keys :Space
    tmux.until do |lines|
      assert_includes lines[3], '1/100#│  │'
      refute lines.any_include?('# │')
    end
  end

  def test_preview_window_hidden_on_focus
    tmux.send_keys "seq 3 | #{FZF} --preview 'echo {}' --bind focus:hide-preview", :Enter
    tmux.until { |lines| assert_includes lines, '> 1' }
    tmux.send_keys :Up
    tmux.until { |lines| assert_includes lines, '> 2' }
  end

  def test_preview_query_should_not_be_affected_by_search
    tmux.send_keys "seq 1 | #{FZF} --bind 'change:transform-search(echo {q:1})' --preview 'echo [{q}/{}]'", :Enter
    tmux.until { |lines| assert_equal 1, lines.match_count }
    tmux.send_keys '1'
    tmux.until { |lines| assert lines.any_include?('[1/1]') }
    tmux.send_keys :Space
    tmux.until { |lines| assert lines.any_include?('[1 /1]') }
    tmux.send_keys '2'
    tmux.until do |lines|
      assert lines.any_include?('[1 2/1]')
      assert_equal 1, lines.match_count
    end
  end

  def test_preview_action_and_prompt
    tmux.send_keys %(seq 100 | #{FZF} --preview 'echo [$FZF_ACTION/$FZF_PROMPT/{q}]' --bind 'space:change-prompt(foo> )'), :Enter
    tmux.until { |lines| assert lines.any_include?('[start/> /]') }
    tmux.send_keys '1'
    tmux.until { |lines| assert lines.any_include?('[char/> /1]') }
    tmux.send_keys :Space, '2'
    tmux.until { |lines| assert lines.any_include?('[char/foo> /12]') }
  end

  def test_preview_wrap_sign_between_ansi_fragments
    tmux.send_keys %(seq 1 | #{FZF} --preview 'echo -e "\\x1b[33m1234567890 \\x1b[mhello"; echo -e "\\x1b[33m1234567890 \\x1b[mhello"' --preview-window 10,wrap-word), :Enter
    tmux.until do |lines|
      assert_equal 1, lines.match_count
      assert_equal(2, lines.count { |line| line.include?('│ 1234567890 │') })
      assert_equal(2, lines.count { |line| line.include?('│ ↳ hello    │') })
    end
  end

  def test_preview_wrap_sign_between_ansi_fragments_overflow
    tmux.send_keys %(seq 1 | #{FZF} --preview 'echo -e "\\x1b[33m123 \\x1b[mhi"; echo -e "\\x1b[33m123 \\x1b[mhi"' --preview-window 2,wrap-word,noinfo), :Enter
    tmux.until do |lines|
      assert_equal 1, lines.match_count
      assert_equal(2, lines.count { |line| line.include?('│ 12 │') })
      assert_equal(0, lines.count { |line| line.include?('│ h') })
    end
  end

  def test_preview_wrap_sign_between_ansi_fragments_overflow2
    tmux.send_keys %(seq 1 | #{FZF} --preview 'echo -e "\\x1b[33m123 \\x1b[mhi"; echo -e "\\x1b[33m123 \\x1b[mhi"' --preview-window 1,wrap-word,noinfo), :Enter
    tmux.until do |lines|
      assert_equal 1, lines.match_count
      assert_equal(2, lines.count { |line| line.include?('│ 1 │') })
      assert_equal(0, lines.count { |line| line.include?('│ h') })
    end
  end

  def test_preview_toggle_before_first_output
    assert tmux.resize(width: 80, height: 24)
    tmux.send_keys "seq 40 | sed 's/^/#{'x' * 70}/' | #{FZF} --scrollbar '|' --preview 'cat #{FIFONAME}' " \
                   "--preview-window left,50%,border-none,hidden --bind 'p:toggle-preview'", :Enter
    2.times do
      tmux.until do |lines|
        assert_equal 40, lines.match_count
        assert_equal 'x', lines[1][39]
      end
      tmux.send_keys :p
      tmux.until { |lines| assert_equal ' ' * 41, lines[1]&.slice(0, 41) }
      tmux.send_keys :p
    end
  end

  def test_preview_toggle_should_redraw_scrollbar
    tmux.send_keys %(seq 1 | #{FZF} --no-border --scrollbar --preview 'seq $((FZF_PREVIEW_LINES + 1))' --preview-border line --bind tab:toggle-preview --header foo --header-border --footer bar --footer-border), :Enter
    tmux.until do |lines|
      assert_equal 1, lines.match_count
      assert_operator lines.count { |line| line.end_with?('│') }, :>, 2
    end
    tmux.send_keys :Tab
    tmux.until do |lines|
      assert_equal(2, lines.count { |line| line.end_with?('│') })
    end
    tmux.send_keys :Tab
    tmux.until do |lines|
      assert_operator lines.count { |line| line.end_with?('│') }, :>, 2
    end
  end
end
