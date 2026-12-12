def ok: . == "accept" or . == "skip" or . == "skipped";
.item as $it
| .events as $ev
| ([$ev[] | select(.kind == "item.created")] | first | .payload.status // "") as $start
| [$ev | to_entries[] | select(.value.kind == "item.transitioned")] as $moves
| [range(0; $moves | length) as $i
    | $moves[$i] as $m
    | (if $i == 0 then 0 else $moves[$i - 1].key + 1 end) as $lo
    | (($m.value.payload.from // "") + "->" + ($m.value.payload.to // "")) as $t
    | [$ev[$lo:$m.key][] | select((.kind == "gate.start" or .kind == "gate.run") and .payload.transition == $t)] as $g
    | ($g | map(.payload.attempt) | last) as $att
    | [$g[] | select(.payload.attempt == $att)] as $a
    | {t: $t, forced: ($m.value.payload.reason != null),
       runs: [$a[] | select(.kind == "gate.run") | .payload | {gate, result}],
       starts: ([$a[] | select(.kind == "gate.start")] | length)}] as $j
| [$j[] | . as $x
    | if $x.forced then "\($x.t) was forced past its gates"
      elif ($x.runs | length) < $x.starts then "\($x.t) has a gate that started and recorded no result"
      else ($x.runs[] | select(.result | ok | not) | "\($x.t): gate \(.gate) \(.result)") end] as $bad
| (if $it == null or $it.kind != "story" then "- raised: fails: \($sid) is not a story on the ledger"
   elif (($it.tags // []) | index($tag)) == null then "- raised: fails: \($sid) does not claim this pull request; tag it \($tag)"
   else "- raised: holds: \($sid) is a story and claims this pull request (\($tag))" end),
  (if ($j | length) == 0 then "- proceed: fails: \($sid) never left \($start)"
   elif ($j[0].t | startswith($start + "->") | not) then "- proceed: fails: the first move of \($sid), \($j[0].t), is not out of its start state \($start)"
   elif ($j[0].runs | length) == 0 then "- proceed: fails: \($sid) left \($start) by \($j[0].t) with no gate"
   elif ([$j[0].runs[] | select(.result == "accept")] | length) == 0 then "- proceed: fails: \($sid) left \($start) by \($j[0].t) with every gate skipped, none accepting"
   elif $j[0].forced or ([$j[0].runs[] | select(.result | ok | not)] | length) > 0 then "- proceed: fails: \($sid) left \($start) by \($j[0].t) past a gate that did not accept"
   else "- proceed: holds: \($sid) left \($start) by \($j[0].t), its gates accepting (\([$j[0].runs[].gate] | join(", ")))" end),
  (if ($bad | length) > 0 then "- gates: fails: \($bad | join("; "))"
   else "- gates: holds: each of the \($j | length) moves of \($sid) passed every gate it ran" end),
  (($it.status // "") as $s
   | if (["done", "cancelled", "blocked", "decision", $start] | index($s)) != null
     then "- state: fails: \($sid) is \(if $s == "" then "in no state" else $s end), not in its delivery"
     else "- state: holds: \($sid) is \($s)" end)
