# Strings. Pure and generic: no nixlab settings here.
{ lib }:

{
  # A string as words, as a shell or systemd reads it: separated by spaces
  # (tabs, newlines), except inside "..." or '...' (the quotes removed; a
  # backslash keeps the next character as it is): "A=b c" D=e. With an
  # unterminated quote: onUnterminated (a throw, say).
  words =
    { onUnterminated }:
    v:
    let
      step =
        st: ch:
        if st.escape then
          st
          // {
            cur = st.cur + ch;
            escape = false;
          }
        else if ch == "\\" then
          st
          // {
            escape = true;
            started = true;
          }
        else if st.quote != null then
          (if ch == st.quote then st // { quote = null; } else st // { cur = st.cur + ch; })
        else if ch == "\"" || ch == "'" then
          st
          // {
            quote = ch;
            started = true;
          }
        else if ch == " " || ch == "\t" || ch == "\n" then
          (
            if st.started then
              st
              // {
                words = st.words ++ [ st.cur ];
                cur = "";
                started = false;
              }
            else
              st
          )
        else
          st
          // {
            cur = st.cur + ch;
            started = true;
          };
      end = lib.foldl' step {
        words = [ ];
        cur = "";
        quote = null;
        escape = false;
        started = false;
      } (lib.stringToCharacters (toString v));
    in
    if end.quote != null then onUnterminated else end.words ++ lib.optional end.started end.cur;

  # A string split at the first sep: { name; value; } ("a=b=c" on "=":
  # a and b=c), value "" without sep. (With splitString: it keeps the
  # string's store paths as dependencies, as builtins.match wouldn't.)
  splitFirst =
    sep: s:
    let
      p = lib.splitString sep s;
    in
    {
      name = lib.head p;
      value = lib.concatStringsSep sep (lib.tail p);
    };

  # The names in known at most 2 edits from s, for a "did you mean". (With
  # lib.strings.levenshtein: levenshteinAtMost misses a doubled or dropped
  # letter, "jelyfin" for "jellyfin". Names whose length is off by more
  # than 2 can't be that close: skipped before the full comparison.)
  near =
    known: s:
    let
      n = lib.stringLength s;
      close = d: lib.stringLength d - n <= 2 && n - lib.stringLength d <= 2;
    in
    lib.filter (d: close d && lib.strings.levenshtein s d <= 2) known;

  # Free text (a description, a summary, ...) as one Markdown table cell:
  # its newlines and runs of whitespace collapsed to a single space (a
  # multi-line source would otherwise end the row early), and its `|`,
  # `<` and `>` escaped (a bare `|` would split the cell, and mdBook reads
  # a bare `<`/`>` as an HTML tag).
  mdCell =
    s:
    let
      spaced = lib.replaceStrings [ "\n" "\t" "\r" ] [ " " " " " " ] (toString s);
      collapsed = lib.concatStringsSep " " (lib.filter (w: w != "") (lib.splitString " " spaced));
    in
    lib.replaceStrings [ "|" "<" ">" ] [ "\\|" "&lt;" "&gt;" ] collapsed;
}
