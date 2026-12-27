#!/bin/bash
#
# wf-merge-rules — the rules of the merge check (hooks/wf-merge-check.sh), with
# no git, no gh and no files, so their tables can be tested by sourcing this.
#
#   wm_merge_calls <command>   one TSV line per merge the command runs:
#                              tool \t dir \t target \t repo
#                              tool: gh | glab; dir: the last `cd` before it
#                              (empty: the hook's cwd); target: what was passed
#                              (empty: the current branch); repo: -R/--repo.
#                              dir or repo is "?" when the command is too
#                              involved to tell them: the hook then asks.
#   wm_target_kind <target>    current | number | branch | unknown, or
#                              url \t <repo path of the URL>
#   wm_gaps                    status lines of `wf-review.sh status` on stdin →
#                              one line per thing the record lacks; none when
#                              the merge can go ahead.
#   wm_reason <what>           gap lines on stdin → the text of the ask.
#
# A merge counts only in command position: `echo "gh pr merge 1"`, a heredoc
# body or a comment is text, not a merge. Quotes keep a word whole; ; && || | &
# ( ) and newlines end a command. `bash -c "…"` and `eval` are not looked into
# (a known limit, in the backlog).

# Splits a command into simple commands, one per line, words separated by \037
# (unit separator), quotes removed. Heredoc bodies and comments are dropped.
# A command substitution, $( ) or backticks, quoted or not, runs: its commands
# are listed too, and the word that held it gets "$(…)" in its place, so a
# target built from one is never taken for a PR it does not name.
# Each line starts with where the command runs, so a `cd` is applied only where
# it holds: - the command itself, S<n> inside substitution or subshell n, N in
# a nested one, P in a pipeline, H in a heredoc body, A inside arithmetic (read
# after the rest of the line).
wm__words() {
  printf '%s' "$1" | awk '
    BEGIN { RS = "\001"; US = "\037" }
    function flush_word() {
      if (inword) { if (drop) drop = 0; else cmd = cmd (ncmd++ ? US : "") word; word = ""; inword = 0 }
    }
    function flush_cmd() {
      flush_word()
      if (ncmd) print (pass ? "A" : sp > 1 ? "N" : sp ? (pd[sp] ? "N" : "S" sid[sp]) : \
                       pp > 1 ? "N" : pp ? "S" pid[pp] : i <= hend ? "H" : piped ? "P" : "-") US cmd
      cmd = ""; ncmd = 0; drop = 0; piped = 0
    }
    function match_paren(t, p,   d, k, ch, qq) {   # the ) that closes the ( at p, or 0
      d = 0; qq = ""
      for (k = p; k <= length(t); k++) {
        ch = substr(t, k, 1)
        if (qq != "") { if (ch == qq) qq = ""; else if (ch == "\\" && qq == "\"") k++; continue }
        if (ch == "\\") { k++; continue }
        if (ch == "\x27" || ch == "\"") { qq = ch; continue }
        if (ch == "(") d++
        else if (ch == ")" && --d == 0) return k
      }
      return 0
    }
    function body_subs(b,   k, ch, m, out) {    # the commands an unquoted heredoc body runs
      out = ""
      for (k = 1; k <= length(b); k++) {
        ch = substr(b, k, 1)
        if (ch == "\\") { k++; continue }
        if (substr(b, k, 3) == "$((") {   # arithmetic only as the main loop decides
          m = match_paren(b, k + 2)
          if (m && substr(b, m + 1, 1) == ")") { out = out body_subs(substr(b, k + 3, m - k - 3)); k = m + 1; continue }
        }
        if (substr(b, k, 2) == "$(") {
          m = match_paren(b, k + 1); if (!m) break
          out = out substr(b, k + 2, m - k - 2) "\n"; k = m; continue
        }
        if (ch == "`") {
          m = index(substr(b, k + 1), "`"); if (!m) break
          out = out substr(b, k + 1, m - 1) "\n"; k += m; continue
        }
      }
      return out
    }
    function open_sub(kind) {   # save the command being read, start the substitution
      sp++; sid[sp] = ++nsub; sk[sp] = kind; sq[sp] = q; sc[sp] = cmd; sn[sp] = ncmd; sw[sp] = word
      si[sp] = inword; sd[sp] = drop; pd[sp] = 0
      q = ""; cmd = ""; ncmd = 0; word = ""; inword = 0; drop = 0
    }
    function close_sub() {      # end it, and go back to the command that held it
      flush_cmd(); q = sq[sp]; cmd = sc[sp]; ncmd = sn[sp]; drop = sd[sp]
      word = sw[sp] "$(\342\200\246)"; inword = 1; sp--
    }
    {
      # Commands found inside arithmetic are read in a pass of their own.
      src = $0; extra = ""; pass = 0; nsub = 0
      do {
      s = src; n = length(s); i = 1; q = ""; word = ""; inword = 0; cmd = ""; ncmd = 0
      nhd = 0; drop = 0; sp = 0; hend = 0; pp = 0; piped = 0; lastpipe = 0
      while (i <= n) {
        c = substr(s, i, 1)
        # A newline inside quotes is part of the word: kept as a space, so the
        # text after it is never read as a command of its own.
        if (q == "\x27") { if (c == "\x27") q = ""; else word = word (c == "\n" ? " " : c); i++; continue }
        if (substr(s, i, 3) == "$((") {
          # Arithmetic when the inner ( closes right before a ) — as bash
          # decides; else a substitution whose first command is a subshell.
          m = match_paren(s, i + 2)
          if (m && substr(s, m + 1, 1) == ")") {
            extra = extra body_subs(substr(s, i + 3, m - i - 3))
            word = word substr(s, i, m + 2 - i); inword = 1; i = m + 2; continue
          }
          open_sub("("); i += 2; continue
        }
        if (substr(s, i, 2) == "$(") { open_sub("("); i += 2; continue }
        if (c == "`") { if (sp && sk[sp] == "`") close_sub(); else open_sub("`"); i++; continue }
        if (q == "\"") {
          if (c == "\"") q = ""
          else if (c == "\\" && i < n && index("\"\\$`", substr(s, i + 1, 1))) { word = word substr(s, i + 1, 1); i++ }
          else word = word (c == "\n" ? " " : c)
          i++; continue
        }
        if (c == "\\" && i < n) {
          if (substr(s, i + 1, 1) != "\n") { word = word substr(s, i + 1, 1); inword = 1 }
          i += 2; continue
        }
        if (c == "\x27" || c == "\"") { q = c; inword = 1; i++; continue }
        if (c == "#" && !inword) { while (i <= n && substr(s, i, 1) != "\n") i++; continue }
        if (c == "<" && substr(s, i, 2) == "<<" && substr(s, i, 3) != "<<<") {
          # A heredoc: remember its delimiter; its body starts at the next newline.
          flush_word(); i += 2; strip = 0
          if (substr(s, i, 1) == "-") { strip = 1; i++ }
          while (substr(s, i, 1) == " " || substr(s, i, 1) == "\t") i++
          d = ""; quoted = 0
          while (i <= n && !index(" \t\n;&|()<>", substr(s, i, 1))) {
            ch = substr(s, i, 1); if (ch != "\x27" && ch != "\"" && ch != "\\") d = d ch; else quoted = 1; i++
          }
          if (d != "" && d !~ /^[0-9]+$/) { hd[++nhd] = d; hs[nhd] = strip; hq[nhd] = quoted }
          continue
        }
        if (c == "\n") {
          piped = lastpipe; lastpipe = 0; flush_cmd(); i++
          # Skip each pending heredoc body. One with an unquoted delimiter runs
          # the $( ) and backticks it holds: those commands are read next, and
          # its text is not.
          again = ""
          for (h = 1; h <= nhd; h++) {
            while (i <= n) {
              e = index(substr(s, i), "\n"); line = e ? substr(s, i, e - 1) : substr(s, i)
              i += e ? e : length(line) + 1
              if (hs[h]) sub(/^\t+/, "", line)
              if (line == hd[h]) break
              if (!hq[h]) again = again line "\n"
            }
          }
          if (again != "") { again = body_subs(again); s = again "\n" substr(s, i); n = length(s); i = 1; hend = length(again) + 1 }
          nhd = 0; continue
        }
        if (c == "<" || c == ">") {
          # A redirection: its fd and its target are not words of the command.
          if (inword && word ~ /^[0-9]+$/) { word = ""; inword = 0 } else flush_word()
          while (i <= n && index("<>&|", substr(s, i, 1))) i++
          drop = 1; continue
        }
        if (c == ")" && sp && sk[sp] == "(" && pd[sp] == 0) { close_sub(); i++; continue }
        if (index(";&|()", c)) {
          # A pipeline runs each of its commands in a subshell; so does ( ).
          ispipe = (c == "|" && substr(s, i + 1, 1) != "|" && substr(s, i - 1, 1) != "|")
          piped = ispipe || lastpipe; flush_cmd(); lastpipe = ispipe
          # After the flush: the command before a ( or up to a ) is the one that
          # ran outside or inside it.
          if (c == "(") { if (sp) pd[sp]++; else { pp++; pid[pp] = "p" (++nsub) } }
          if (c == ")") { if (sp) { if (pd[sp]) pd[sp]-- } else if (pp) pp-- }
          i++; continue
        }
        if (c == " " || c == "\t") { flush_word(); i++; continue }
        word = word c; inword = 1; i++
      }
      piped = lastpipe; flush_cmd()
      src = extra; extra = ""; pass++
      } while (src != "")
    }'
}

wm_merge_calls() {
  wm__words "$1" | awk -F '\037' '
    BEGIN {
      # Wrappers that run a command: their short options that take a value,
      # and their long ones (between spaces).
      WSHORT["sudo"] = "ugChpUrtDRTac"; WLONG["sudo"] = " user group chdir host prompt other-user role type close-from command-timeout login-class chroot auth-type "
      WSHORT["nice"] = "n";             WLONG["nice"] = " adjustment "
      WSHORT["timeout"] = "ks";         WLONG["timeout"] = " kill-after signal "
      WSHORT["env"] = "uCS";            WLONG["env"] = " unset chdir split-string "
      WSHORT["exec"] = "a";             WLONG["exec"] = " "
      WSHORT["time"] = "fo";            WLONG["time"] = " format output "
      WSHORT["command"] = "";           WLONG["command"] = " "
      WSHORT["nohup"] = "";             WLONG["nohup"] = " "
    }
    function clean(v) { gsub(/[\t\n]/, " ", v); return v }
    function join(base, d) {
      if (d == "" || d == "?" || d == "~" || d ~ /^~\// || d ~ /^\//) return d
      if (base == "?") return "?"
      return base == "" ? d : base "/" d
    }
    {
      # Where this command runs, and the directory a cd in it changes.
      where = $1
      if (where == "-" || where == "P") base_dir = dir
      else if (where ~ /^S/) base_dir = (where in subdir) ? subdir[where] : dir
      else if (where == "H") base_dir = hdirty ? "?" : dir
      else base_dir = anydir ? "?" : dir     # N and A: what came before is not known
      # The repo gh would use there: a subshell inherits the exported one.
      if (where ~ /^S/) base_repo = (where in subrepo) ? subrepo[where] : gh_repo
      else if (where == "-" || where == "P") base_repo = gh_repo
      else base_repo = anyrepo ? "?" : gh_repo
      # Prefixes and wrappers before the command: assignments (GH_REPO names
      # the repo gh merges in), keywords, and env/sudo/nice/nohup/timeout.
      k = 2; envrepo = ""; seen = 0; cdir = ""; nchdir = 0
      while (k <= NF) {
        if ($k ~ /^GH_REPO=/) { envrepo = substr($k, 9); seen = 1; anyrepo = 1; k++; continue }
        if ($k ~ /^[A-Za-z_][A-Za-z0-9_]*=/ || $k ~ /^(\{|\}|!|then|do|else|elif|if|while|until|export)$/) { k++; continue }
        if ($k in WSHORT) {
          # A wrapper: step over its options as getopt reads them, then go on
          # with the command it runs (for timeout, its duration first).
          wr = $k; k++
          # env -C and sudo -D run it in another directory.
          dl = (wr == "env") ? "C" : (wr == "sudo") ? "D" : ""
          while (k <= NF && ($k ~ /^-./ || ($k == "-" && wr == "env")) && $k != "--") {
            o = $k; k++
            if (o ~ /^--/) {
              if (o ~ /^--chdir=/ && dl != "") { cdir = join(cdir, substr(o, 9)); nchdir++ }
              else if (o !~ /=/ && index(WLONG[wr], " " substr(o, 3) " ")) { if (o == "--chdir" && dl != "") { cdir = join(cdir, $k); nchdir++ }; k++ }
              continue
            }
            for (c = 2; c <= length(o); c++) {
              l = substr(o, c, 1)
              if (index(WSHORT[wr], l)) {
                v = (c == length(o)) ? $k : substr(o, c + 1)
                if (c == length(o)) k++
                if (l == dl) { cdir = join(cdir, v); nchdir++ }
                break
              }
            }
          }
          if ($k == "--") k++
          if (wr == "timeout") k++
          continue
        }
        break
      }
      # More than one directory option: which one holds is not worth guessing.
      if (nchdir > 1) cdir = "?"
      if (nchdir) anydir = 1
      # Only assignments (export included): a GH_REPO set here holds for what
      # follows, unless it is set in a subshell.
      if (k > NF) {
        if (seen && where == "-") gh_repo = envrepo
        else if (seen && where ~ /^S/) subrepo[where] = envrepo
        next
      }
      w = $k; base = w; sub(/.*\//, "", base)
      if (w == "cd" || w == "pushd" || w == "popd") {
        # popd goes back to a directory this does not keep: unknown.
        to = (w == "popd") ? "?" : (k + 1 <= NF && $(k + 1) != "-") ? join(base_dir, $(k + 1)) : "~"
        anydir = 1
        if (where == "-") dir = to
        else if (where ~ /^S/) subdir[where] = to
        else if (where == "H") hdirty = 1
        next
      }
      if (base == "gh" && $(k + 1) == "pr" && $(k + 2) == "merge") { tool = "gh"; vf = "^(-R|--repo|-b|--body|-F|--body-file|-t|--subject|-A|--author-email|--match-head-commit)$"; vs = "^-[RbFtA]." }
      else if (base == "glab" && $(k + 1) == "mr" && $(k + 2) == "merge") { tool = "glab"; vf = "^(-R|--repo|-m|--message|--squash-message|--sha)$"; vs = "^-[Rm]." }
      else next
      target = ""; repo = (tool == "gh") ? (seen ? envrepo : base_repo) : ""; skip = 0
      for (j = k + 3; j <= NF; j++) {
        a = $j
        if (a == "--help" || a == "-h" || a == "--disable-auto") { skip = 1; break }
        if (a ~ /^--repo=/) { repo = substr(a, 8); continue }
        if (a ~ /^-R./) { repo = substr(a, 3); continue }
        if (a ~ vf) { if (a == "-R" || a == "--repo") repo = $(j + 1); j++; continue }
        if (a ~ /^--[^=]+=/ || a ~ vs) continue
        if (a ~ /^-/) continue
        if (target == "") target = a
      }
      if (!skip) printf "%s\t%s\t%s\t%s\n", tool, clean(cdir == "" ? base_dir : join(base_dir, cdir)), clean(target), clean(repo)
    }'
}

wm_target_kind() {
  local t="$1"
  case "$t" in
    "") echo current ;;
    *[!0-9]*) ;;
    *) echo number; return ;;
  esac
  [ -n "$t" ] || return 0
  case "$t" in
    http://*|https://*)
      local p="${t#*://}"; p="${p#*/}"            # drop scheme and host
      case "$p" in
        */-/merge_requests/*) p="${p%%/-/merge_requests/*}" ;;
        */pull/*)             p="${p%%/pull/*}" ;;
        *) echo unknown; return ;;
      esac
      printf 'url\t%s\n' "$p" ;;
    *[\$\`\*\?\[\ ]*|-*|*..*) echo unknown ;;
    *) echo branch ;;
  esac
}

wm_gaps() {
  awk -F '=' '
    { k = $1; v = substr($0, length(k) + 2) }
    k == "cycle" { cycle = v }
    k == "rounds" { rounds = v }
    k == "unreviewed" { unrev = v }
    k == "after_close" { after = v }
    k == "important" { imp = v }
    k == "left" && v ~ /^important: / { left = left (left == "" ? "" : "; ") substr(v, 12) }
    END {
      if (cycle == "none") { print "no review is recorded for this branch"; exit }
      if (cycle == "open") {
        print "its review cycle is still open (" rounds + 0 " round" (rounds == 1 ? "" : "s") " recorded)"
        if (unrev + 0 > 0) print unrev " commit" (unrev == 1 ? " is" : "s are") " not reviewed"
        if (imp + 0 > 0) print imp " important finding" (imp == 1 ? " is" : "s are") " still open"
      }
      if (cycle == "closed") {
        if (after + 0 > 0) print after " commit" (after == 1 ? " was" : "s were") " made after the cycle closed and not reviewed"
        if (imp + 0 > 0) print "the cycle closed leaving " imp " important finding" (imp == 1 ? "" : "s") (left == "" ? "" : ": " left)
      }
    }'
}

wm_reason() {
  local gaps
  gaps="$(sed 's/^/- /')"
  printf 'Merge check: before merging %s, the review record says:\n%s\nMerge only if the user agrees to merge with this missing.' "$1" "$gaps"
}
