# Reads the marker on a comment's last line, for trusted-threads.sh and reply.sh.
#
# A marker counts only in two forms, and never inside a fence as this pass
# reads fences, which is line by line rather than as Markdown does, so a
# layout it misreads can go either way (spec Concerns): its line is the
# marker alone after up to three spaces, or, for an answer, the agent
# one-line "Fixed in <sha>." form at the top of the comment or after a blank
# line. A fence opened above it and never closed makes it code. One pass
# over the lines, so a long comment costs no more than reading it.
# An open fence is kept as its opening run, which a closing run starts with,
# so each line is tested against fixed patterns only. A backtick run followed
# by another backtick on its line is inline code, not a fence. A fence may
# start a list item, after its bullet or number.
def fence_open: reduce .[] as $x (null; . as $f
    | if $f == null then
        [$x | capture("^ {0,3}(?:(?:[-+*]|[0-9]{1,9}[.)]) +)?(?:(?<b>`{3,})[^`]*|(?<t>~{3,}).*)$")] | .[0] | .b // .t
      elif [$x | capture("^ {0,3}(?<r>`+|~+)\\s*$")] | .[0].r // "" | startswith($f) then null
      else $f end);
def tail_marker: [split("\n")[] | rtrimstr("\r")] as $ls
  | ([range($ls | length) | select($ls[.] | test("\\S"))] | last) as $i
  | if $i == null or ($ls[:$i] | fence_open) != null then ""
    else $ls[$i] as $l
    | if $l | test("^ {0,3}<!-- ") then $l | sub("^ +"; "")
      elif ($i == 0 or ($ls[$i - 1] | test("\\S") | not))
        and ($l | test("^Fixed in [0-9a-f]{7,40}\\. <!-- babysit-pr: answered [^>]* -->\\s*$"))
      then "<!-- " + ($l | split("<!-- ") | last)
      else "" end
    end;
