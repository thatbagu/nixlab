# Strings. Pure and generic: no nixlab settings here.
{ lib }:

{
  # A string as words, as a shell or systemd reads it: separated by spaces
  # (tabs, newlines), except inside "..." or '...' (the quotes removed; a
  # backslash keeps the next character as it is): "A=b c" D=e. With an
  # unterminated quote: onUnterminated if given (a throw, say), else the
  # words so far.
  words =
    {
      onUnterminated ? null,
    }:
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
    if end.quote != null && onUnterminated != null then
      onUnterminated
    else
      end.words ++ lib.optional end.started end.cur;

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
}
