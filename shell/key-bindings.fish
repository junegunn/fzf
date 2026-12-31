#     ____      ____
#    / __/___  / __/
#   / /_/_  / / /_
#  / __/ / /_/ __/
# /_/   /___/_/ key-bindings.fish
#
# - $FZF_CTRL_T_COMMAND
# - $FZF_CTRL_T_OPTS
# - $FZF_CTRL_R_COMMAND
# - $FZF_CTRL_R_OPTS
# - $FZF_ALT_C_COMMAND
# - $FZF_ALT_C_OPTS

# Key bindings
# ------------
function fzf_key_bindings

  # The oldest supported fish version is 3.4.0. For this message being able to be
  # displayed on older versions, the command substitution syntax $() should not
  # be used anywhere in the script, otherwise the source command will fail.
  if string match -qr -- '^[12]\\.|^3\\.[0-3]' $version
    echo "fzf key bindings script requires fish version 3.4.0 or newer." >&2
    return 1
  else if not command -q fzf
    echo "fzf was not found in path." >&2
    return 1
  end

  function __fzf_defaults
    # $argv[1]: Prepend to FZF_DEFAULT_OPTS_FILE and FZF_DEFAULT_OPTS
    # $argv[2..]: Append to FZF_DEFAULT_OPTS_FILE and FZF_DEFAULT_OPTS
    test -n "$FZF_TMUX_HEIGHT"; or set -l FZF_TMUX_HEIGHT 40%
    string join ' ' -- \
      "--height $FZF_TMUX_HEIGHT --min-height=20+ --bind=ctrl-z:ignore" $argv[1] \
      (test -r "$FZF_DEFAULT_OPTS_FILE"; and string join -- ' ' <$FZF_DEFAULT_OPTS_FILE) \
      $FZF_DEFAULT_OPTS $argv[2..]
  end

  function __fzfcmd
    test -n "$FZF_TMUX_HEIGHT"; or set -l FZF_TMUX_HEIGHT 40%
    if test -n "$FZF_TMUX_OPTS"
      echo "fzf-tmux $FZF_TMUX_OPTS -- "
    else if test "$FZF_TMUX" = "1"
      echo "fzf-tmux -d$FZF_TMUX_HEIGHT -- "
    else
      echo "fzf"
    end
  end

  function __fzf_parse_commandline -d 'Parse the current command line token and return split of existing filepath, fzf query, and optional -option= prefix'
    set -l fzf_query ''
    set -l prefix ''
    set -l dir '.'

    set -l -- match_regex '(?<fzf_query>[\\s\\S]*?(?=\\n?$)$)'
    set -l -- prefix_regex '^-[^\\s=]+=|^-(?!-)\\S'

    # Set $prefix (unless after a standalone "--" token) and expanded
    # $fzf_query with preserved trailing newlines.
    if string match -qr -- '^\\d\\d+|^[4-9]' $version
      # fish v4.0.0 and newer
      commandline -xpc | string match -q -- --
      or set -- match_regex "(?<prefix>$prefix_regex)?$match_regex"
      string match -q -r -- $match_regex (commandline --current-token --tokens-expanded | string collect -N)
    else
      commandline -opc | string match -q -- --
      or set -- match_regex "(?<prefix>$prefix_regex)?$match_regex"
      string match -q -r -- $match_regex (commandline --current-token --tokenize | string collect -N)
      eval set -- fzf_query (string escape -n -- $fzf_query | string replace -r -a '^\\\\(?=~)|\\\\(?=\\$\\w)' '')
    end

    if test -n "$fzf_query"
      # Normalize path in $fzf_query, set $dir to the longest existing directory.
      if string match -qr -- '^\\d\\d+|^4|^3\\.[5-9]' $version
        # fish v3.5.0 and newer
        set -- fzf_query (path normalize -- $fzf_query)
        set -- dir $fzf_query
        while not path is -d $dir
          set -- dir (path dirname $dir)
        end
      else
        string match -q -r -- '(?<fzf_query>^[\\s\\S]*?(?=\\n?$)$)' \
          (string replace -r -a -- '(?<=/)/|(?<!^)/+(?!\\n)$' '' $fzf_query | string collect -N)
        set -- dir $fzf_query
        while not test -d "$dir"
          set -- dir (dirname -z -- "$dir" | string split0)
        end
      end

      if not string match -q -- '.' $dir; or string match -qr -- '^\\.(/|$)' $fzf_query
        # Strip $dir from $fzf_query - preserve trailing newlines.
        if string match -qr -- '^\\d\\d+|^[4-9]' $version
          # fish v4.0.0 and newer
          string match -q -r -- '^'(string escape --style=regex -- $dir)'/?(?<fzf_query>[\\s\\S]*)' $fzf_query
        else
          string match -q -r -- '^/?(?<fzf_query>[\\s\\S]*?(?=\\n?$)$)' \
            (string replace -- "$dir" '' $fzf_query | string collect -N)
        end
      end
    end

    string escape -n -- "$dir" "$fzf_query" "$prefix"
  end

  # Store current token in $dir as root for the 'find' command
  function fzf-file-widget -d "List files and folders"
    set -l commandline (__fzf_parse_commandline)
    set -l dir $commandline[1]
    set -l fzf_query $commandline[2]
    set -l prefix $commandline[3]

    set -lx FZF_DEFAULT_OPTS (__fzf_defaults \
      "--reverse --walker=file,dir,follow,hidden --scheme=path" \
      "--multi $FZF_CTRL_T_OPTS --print0")

    set -lx FZF_DEFAULT_OPTS_FILE

    set -lx FZF_DEFAULT_COMMAND

    if test -n "$FZF_CTRL_T_COMMAND"
      set -f result (eval $FZF_CTRL_T_COMMAND \| (__fzfcmd) --query=$fzf_query | string split0)
    else
      set -f result (eval (__fzfcmd) --walker-root=$dir --query=$fzf_query | string split0)
    end

    test -n "$result"
    and commandline -rt -- (string join -- ' ' $prefix(string escape -n -- $result))' '

    commandline -f repaint
  end

  function fzf-history-widget -d "Show command history"
    # Get fish major, minor, patch (empty on beta releases) version numbers
    set -l -- v (string match -rg -- '^(\\d+)\\.(\\d+)(?:\\.(\\d+))?' $version)
    or set -- v 3 4 0

    # Get the command line data
    set -l -- command_line (commandline)
    set -l -- cursor_line (commandline --line)

    # Set tabstop length - use user value if set
    set -l defaults (__fzf_defaults '--tabstop=4')
    set -l tabstop (string match -rga -- '--tabstop(?:=|\\s+)["\']?0*([1-9]\\d*)' "$defaults $FZF_CTRL_R_OPTS")[-1]

    # Set the time format of command prefix (customizable by user variable)
    if test -n "$FZF_CTRL_R_TIMEFORMAT"
      # Replace tabs and unescaped %t with the number of spaces in $tabstop
      set -f timeformat (string replace -ra -- '%%(*SKIP)(*F)|%t|\\t' (string repeat -Nn $tabstop ' ') "$FZF_CTRL_R_TIMEFORMAT")
      # Expand the string and get its length
      set -l prefix (builtin history -n 1 --show-time="$timeformat%t" 2>/dev/null | string split -f 1 -m 1 \t)[1]
      set -f timeformat_length (string length --visible -- "$prefix")
    else
      # Default values
      set -f timeformat '%s'
      set -f timeformat_length 10
    end

    # Set the time format of the highlighted command in preview
    set -l timeformat_preview '%F %T'
    set -l timeformat_preview_length 19

    # If formats match, don't switch to the same format twice
    if test "$timeformat"  = "$timeformat_preview"
      set -f change_with_nth '3..|2..'
    else
      set -f change_with_nth '1,3..|3..|2..'
    end

    # Set the history list command
    set -l -- FZF_CTRL_R_COMMAND 'builtin history --null' \
      '--show-time=(set_color $fish_color_comment 2>/dev/null; or set_color normal)"$timeformat_preview%t$timeformat%t"(set_color normal)'

    # Fish 4.3.3+: Enable syntax highlighting colors of commands in history list
    test "$v[1]" -gt 4 -o \( "$v[1]" -eq 4 -a \( "$v[2]" -gt 3 -o \( "$v[2]" -eq 3 -a -n "$v[3]" -a "$v[3]" -ge 3 \) \) \)
    and set -a -- FZF_CTRL_R_COMMAND '--color=always'

    # The name of the main function will be used as prefix for the functions
    # that are going to be run in a subshell by fzf.
    set -l -- f (status function)

    # Output the optimal value of `with-nth` according to the available columns
    function $f.with_nth
      set -l -- columns (string match -r -- '^\\d+$' "$FZF_COLUMNS")
      or set -- columns $COLUMNS

      if test "$columns" -gt 120
        echo -- 1,3..
      else if test "$columns" -gt 100
        echo -- 2..
      else
        echo -- 3..
      end
    end

    # Output the show or hide preview option, according to the terminal size,
    # the type of highlighted command, and selection count.
    function $f.transform_preview -a fzf_tabstop
      if test "$FZF_COLUMNS" -lt 88
        echo "hide-preview+hide-preview2"
        return
      end

      if test "$FZF_SELECT_COUNT" -gt 0
        echo "show-preview+show-preview2"
        return
      end

      switch "$FZF_WITH_NTH"
        case 1,3..; set -f fields 1,3
        case 2..; set -f fields 2,3
        case '*'; set -f fields 3
      end

      set -l command_length (string replace -ra -- '\\n|\\r' '_' "$FZF_CURRENT_ITEM" | string split -f $fields -m 2 \t | string length --visible)
      if set -lq command_length[2]
        set -f required_columns (math "ceil(($command_length[1] + 1) / $fzf_tabstop) x $fzf_tabstop + 3 + $command_length[2]")
      else
        set -f required_columns (math $command_length + 3)
      end

      set -l lines_count (string collect -- $FZF_CURRENT_ITEM | fish_indent | count)

      echo -n "hide-preview2+"

      if test "$lines_count" -gt 1 -o \( -z "$FZF_WRAP" -a "$required_columns" -gt "$FZF_COLUMNS" \)
        echo "show-preview"
      else
        echo "hide-preview"
      end
    end

    # Preview the selected and/or highlighted commands, using syntax
    # highlighting colors that are passed as arguments.
    function $f.preview -a fzf_file
      for fish_color in $argv[2..]
        set -f -- (string split -- \t $fish_color)
      end

      set -l -- indent_opt '--ansi'

      if test "$FZF_SELECT_COUNT" -gt 0 -a -n "$fzf_file"
        string match -q -- '3.*' $version
        or set -a -- indent_opt '--only-indent'

        string split0 <$fzf_file | fish_indent $indent_opt
      else
        string replace -r -- '\\t[^\\t]*\\t' '\\n' \#\ $FZF_CURRENT_ITEM | fish_indent $indent_opt
      end
    end

    # The arguments for the preview function, containing the currently defined
    # fish color variables of the active shell session.
    set -l -- preview_color_args (
      for i in (set -n | string match 'fish_color_*')
        string join -- \t $i $$i | string escape -n
      end
    )

    # Create local copy for prepending extra options
    set -la -- FZF_CTRL_R_OPTS

    # Set the initial value of `with-nth`, and enable transform on resize when
    # not overridden by user settings.
    if not set -l with_nth (string match -rga -- '--with-nth(?:=|\\s+)(\\S+)' "$FZF_CTRL_R_OPTS" | string unescape)[-1]
      if test -n "$FZF_CTRL_R_TIMEFORMAT"
        set with_nth '2..'
        set -p FZF_CTRL_R_OPTS "--with-nth=$with_nth"
      else
        set with_nth ($f.with_nth)
        set -p FZF_CTRL_R_OPTS "--with-nth=$with_nth --bind='start,resize:+transform-with-nth($f.with_nth)'"
      end
    end

    # The tab characters required to align wrapped list commands
    switch $with_nth;
      case 1,3..; set -f prefix_length $timeformat_preview_length
      case 2..; set -f prefix_length $timeformat_length
      case '*'; set -f prefix_length 0
    end
    set -l wrap_tabs (test "$prefix_length" -gt 0; and string repeat -Nn (math "ceil(($prefix_length + 1) / $tabstop)") \t)

    # Set preview options unless a preview command is already set by user
    if string match -qr -- '--preview[\\d]*[= ]' "$FZF_CTRL_R_OPTS"
      set -p FZF_CTRL_R_OPTS "--bind='alt-t:change-with-nth($change_with_nth)'"
    else
      set -p -- FZF_CTRL_R_OPTS \
        "--preview='$f.preview {+sf3..} $preview_color_args'" \
        "--preview2='$f.preview \"\" $preview_color_args'" \
        "--preview-window='right,50%,wrap-word,follow,info,hidden'" \
        "--preview2-window='40%,wrap-word,nofollow,info,hidden'" \
        "--bind='alt-t:change-with-nth($change_with_nth)'" \
        "--bind='alt-t,focus,multi,resize:+bg-transform($f.transform_preview $tabstop)'"
    end

    # Create temporary files for storing commands selected for deletion, and
    # for flagging the reformat action.
    set -l -- delete_file (mktemp); or return 1
    set -l -- delete_path (string escape -n -- $delete_file)
    set -l -- no_reformat_flag (mktemp); or return 1

    # Store the definitions of subshell functions, so that they can be made
    # available when fzf executes shell commands, and then erase them.
    set -l -- function_names (functions | string match -- "$f.*")
    set -l -- subshell_functions (string escape -n -- (functions $function_names | string collect))
    functions --erase $function_names

    # Finalize fzf options
    set -lx -- FZF_DEFAULT_OPTS (string join ' ' -- $defaults \
      "--nth=2..,.. --scheme=history --multi --no-multi-line --freeze-left=1" \
      "--no-wrap --wrap-sign='$wrap_tabs↳ ' --preview-wrap-sign='↳ ' --preview2-wrap-sign='↳ '" \
      "--bind='alt-enter:execute-silent(unlink -- $no_reformat_flag &>/dev/null)+accept'" \
      '--bind='(string escape -n -- "shift-delete:execute-silent(cat {+sf3..} >> $delete_path)+exclude-multi") \
      '--bind='(string escape -n -- "ctrl-z:transform(true > $delete_path && echo restore-excluded)") \
      "--bind=ctrl-r:toggle-sort,alt-r:toggle-raw --highlight-line $FZF_CTRL_R_OPTS" \
      "--accept-nth=3.. --delimiter='\t' --ansi --read0 --print0" \
      '--with-shell='(string escape -n -- (status fish-path)" -C $subshell_functions -c"))

    # Options file is already processed by __fzf_defaults
    set -lx FZF_DEFAULT_OPTS_FILE

    # Run fzf
    set -l -- fzf_query (string escape -n -- $command_line[$cursor_line])
    set -l -- result (eval $FZF_CTRL_R_COMMAND \| (__fzfcmd) --query=$fzf_query | string split0 | string collect)

    # Process commands marked for deletion
    if test -s "$delete_file"
      builtin history delete -Ce -- (string split0 <$delete_file)
      builtin history save
    end
    unlink -- $delete_file &>/dev/null

    # Insert selected commands to command line
    if test -n "$result"
      test -O "$no_reformat_flag"
      or set -- result (printf '%s' $result | fish_indent -i | string collect)

      set -- command_line[$cursor_line] "$result"
      commandline -- $command_line[..$cursor_line]

      test "$cursor_line" -eq (count $command_line)
      or commandline -a -- '' $command_line[(math $cursor_line + 1)..]
    end
    unlink -- $no_reformat_flag &>/dev/null

    # Repaint the command line
    commandline -f repaint
  end

  function fzf-cd-widget -d "Change directory"
    set -l commandline (__fzf_parse_commandline)
    set -l dir $commandline[1]
    set -l fzf_query $commandline[2]
    set -l prefix $commandline[3]

    set -lx FZF_DEFAULT_OPTS (__fzf_defaults \
      "--reverse --walker=dir,follow,hidden --scheme=path" \
      "$FZF_ALT_C_OPTS --no-multi --print0")

    set -lx FZF_DEFAULT_OPTS_FILE
    set -lx FZF_DEFAULT_COMMAND

    if test -n "$FZF_ALT_C_COMMAND"
      set -f result (eval $FZF_ALT_C_COMMAND \| (__fzfcmd) --query=$fzf_query | string split0)
    else
      set -f result (eval (__fzfcmd) --walker-root=$dir --query=$fzf_query | string split0)
    end

    if test -n "$result"
      echo -n \n
      cd -- $result
      and commandline -rt -- $prefix
      string repeat -Nn (fish_prompt | count) \n
    end

    commandline -f repaint
  end

  if not set -q FZF_CTRL_R_COMMAND; or test -n "$FZF_CTRL_R_COMMAND"
    if test -n "$FZF_CTRL_R_COMMAND"
      echo "warning: FZF_CTRL_R_COMMAND is set to a custom command, but custom commands are not yet supported for CTRL-R" >&2
    end
    bind \cr fzf-history-widget
    bind -M insert \cr fzf-history-widget
  end

  if not set -q FZF_CTRL_T_COMMAND; or test -n "$FZF_CTRL_T_COMMAND"
    bind \ct fzf-file-widget
    bind -M insert \ct fzf-file-widget
  end

  if not set -q FZF_ALT_C_COMMAND; or test -n "$FZF_ALT_C_COMMAND"
    bind \ec fzf-cd-widget
    bind -M insert \ec fzf-cd-widget
  end

end

# Run setup
fzf_key_bindings
