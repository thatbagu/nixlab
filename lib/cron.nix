# Cron schedules as systemd calendars, for what runs on a schedule in both
# runtimes: a Kubernetes CronJob or VolSync takes the cron, a native systemd
# timer the calendar (native apps' backups). Kubernetes reads these crons in
# UTC, so the calendar is in UTC too.
{ lib }:

{
  # "M H * * *" (daily), "M H * * D" (on those weekdays: 1-5, 0-6, 0,6, 1), and
  # steps (*/N) or lists (a,b) in the minute and hour fields. Anything else
  # (days of the month, months, ranges of hours, names, @daily) is refused
  # with a message rather than run at some other time.
  toCalendar =
    what: cron:
    let
      f = lib.filter (x: x != "" && !lib.isList x) (builtins.split "[ \t]+" cron);
      refuse = throw "${what}: \"${cron}\" can't become a systemd timer: use \"M H * * *\" (daily), \"M H * * D\" (weekdays, e.g. 1-5) or steps like \"*/30 * * * *\", in UTC";
      numbers = s: builtins.match "[0-9]+(,[0-9]+)*" s != null;
      # A minute or hour field: N, a,b, * or */N.
      field =
        s:
        if s == "*" then
          "*"
        else if numbers s then
          s
        else
          let
            step = builtins.match "\\*/([0-9]+)" s;
          in
          if step != null then "0/${lib.head step}" else refuse;
      days = [
        "Sun"
        "Mon"
        "Tue"
        "Wed"
        "Thu"
        "Fri"
        "Sat"
        "Sun"
      ];
      day =
        s:
        let
          n = lib.toInt s;
        in
        if builtins.match "[0-7]" s != null then lib.elemAt days n else refuse;
      # The weekday field: *, a day, a list of days, or a range (1-5).
      # systemd's weeks start on Monday, so a range from Sunday (0-5) is
      # Sunday and the rest (Sun,Mon..Fri): Sun..Fri is refused.
      weekdays =
        s:
        if s == "*" then
          ""
        else
          let
            range = builtins.match "([0-7])-([0-7])" s;
            from = lib.toInt (lib.head range);
            to = lib.toInt (lib.last range);
          in
          if range != null then
            (
              if from > to then
                refuse
              else if from == 0 && to > 0 then
                "Sun,Mon..${day (toString to)} "
              else
                "${day (lib.head range)}..${day (lib.last range)} "
            )
          else if numbers s then
            "${lib.concatMapStringsSep "," day (lib.splitString "," s)} "
          else
            refuse;
    in
    if lib.length f != 5 || lib.elemAt f 2 != "*" || lib.elemAt f 3 != "*" then
      refuse
    else
      "${weekdays (lib.elemAt f 4)}*-*-* ${field (lib.elemAt f 1)}:${field (lib.elemAt f 0)}:00 UTC";
}
