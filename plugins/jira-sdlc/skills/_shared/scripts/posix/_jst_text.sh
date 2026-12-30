# _jst_text.sh — a person's text into JSON, undamaged. Sourced by jira.sh and jsw.sh, never run.
#
# jq's raw input (-R) reads a line in pieces of 4,095 bytes, and a letter of more than one byte that falls across the edge
# becomes U+FFFD: exit 0, nobody told (jq 1.6 and 1.7; backlog item 1088). One line of about 2,000 Hebrew letters is
# enough, and a paragraph is one line. A file given with --rawfile is read whole. So every text a person or an agent
# wrote goes through here, and scripts/check-person-text.sh refuses a new raw input in any script.
# The win/ ports have no jq: they need no twin of this.
#
# jst_json_text [FILE] — FILE's text (without one: stdin's) as one JSON string on stdout, every byte of it. It is never an
# argument of a program, so it may be larger than one can be (131,072 bytes on Linux). jq's exit code: 2, no such file.
jst_json_text() {
  if [ $# -gt 0 ]; then jq -n --rawfile t "$1" '$t'
  else cat | jq -n --rawfile t /dev/stdin '$t'; fi   # cat: a pipe is read from here on, a file put on stdin from its start
}
