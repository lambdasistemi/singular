# The receipt against what the provider emitted while the command ran.
# $r: the receipt (or the registry inspect document); $t: the narrated trace lines; $p: the phase-log lines; $net: the network magic the command was told.
# The trace and the phase log are written by the provider's own events as they happen; the receipt is rendered afterwards from the capabilities.
def kind($q):
  if $q == "Protocol parameters" then "protocolParameters"
  elif $q == "Validated pinned time context" then "networkTime"
  elif $q == "Latest block observation" then "tip"
  elif $q == "Served network" then "servedNetwork"
  elif ($q | startswith("Script credential registration")) then "scriptRegistered"
  elif ($q | startswith("Mint record")) then "mintRecord"
  elif ($q | startswith("Asset history")) then "history"
  elif ($q | test("^(AtAddress|HoldingAsset|HoldingPolicy|AtTxIn|CarryingReferenceScript|AnyOf|AllOf)")) then "outputs"
  else "UNKNOWN: " + $q end;
def firstword: split(" ")[0];

($r.sessionEvidence // null) as $ev
| ($ev // []) as $sessions
| [ $t[] | select(.event == "backend-view-opened") | {session, binding} ] as $opened
| [ $p[] | select(.phase == "view") | {session, binding} ] as $views
| [ $t[] | select(.event == "query" and .source == "Koios" and .session != null) ] as $reads
| [ $t[] | select(.event == "exchange" and .session != null and .name != "network-time") ] as $http
| ["protocolParameters","networkTime","tip","servedNetwork","outputs","history","scriptRegistered","mintRecord"] as $kinds
| [
    # The receipt carries the field itself (an absent key is not null), and what it holds agrees with the trace:
    # a session opened means evidence for it, and no session opened means the field says so, as null.
    { check: "evidence-present",
      ok: (($r | type == "object" and has("sessionEvidence"))
           and (if ($opened | length) > 0 then ($ev | type == "array" and length > 0) else ($ev == null) end)),
      detail: ("the receipt " + (if ($r | type == "object" and has("sessionEvidence")) then "has" else "lacks" end) + " the sessionEvidence field, "
               + (if $ev == null then "null" else "an array of " + ($sessions | length | tostring) + " session(s) and " + ([ $sessions[].facts | length ] | add | tostring) + " fact(s)" end)
               + "; the trace opened " + ($opened | length | tostring) + " session(s)") },

    { check: "every-evidence-session-is-one-the-provider-opened",
      ok: ([ $sessions[] | .session as $s | ($opened | map(.session) | index($s)) != null ] | all),
      detail: ("receipt sessions the trace never opened: " + ([ $sessions[] | .session | select(. as $s | ($opened | map(.session) | index($s)) == null) ] | tostring)) },

    { check: "trace-and-phase-log-saw-the-same-sessions",
      ok: (($opened | sort_by(.session)) == ($views | sort_by(.session))),
      detail: ("trace " + ($opened | length | tostring) + ", phase log " + ($views | length | tostring)) },

    { check: "every-session-is-unbound-in-the-observations-and-in-the-receipt",
      ok: ( ([ $opened[] | .binding ] | all(. == "Unbound")) and ([ $sessions[] | .binding.kind ] | all(. == "Unbound")) ),
      detail: "binding kinds" },

    { check: "receipt-binding-is-the-binding-the-trace-names",
      ok: ([ $sessions[] | .session as $s | .binding.kind == ($opened | map(select(.session == $s)) | .[0].binding) ] | all),
      detail: "per session" },

    { check: "facts-belong-to-their-session-network-and-binding",
      ok: ([ $sessions[] | . as $s | .networkMagic == $net and ([ .facts[] | .session == $s.session and .networkMagic == $net and .binding == $s.binding ] | all) ] | all),
      detail: ("network " + ($net | tostring)) },

    { check: "every-fact-is-unverified-with-its-reason-or-refused-with-its-refusal",
      ok: ([ $sessions[].facts[] |
             (.verdict == "Unverified" and .reason == "NoVerifierConfigured" and .witnessPresent == false)
             or (.verdict == "Refused" and .reason == null and ((.value.refusal // "") | length > 0)) ] | all),
      detail: ("verdicts " + ([ $sessions[].facts[].verdict ] | group_by(.) | map({(.[0]): length}) | add | tostring)) },

    { check: "no-fact-has-a-kind-this-check-does-not-know",
      ok: ([ $sessions[].facts[] | kind(.query) | startswith("UNKNOWN") ] | any | not),
      detail: ([ $sessions[].facts[] | kind(.query) | select(startswith("UNKNOWN")) ] | unique | tostring) },

    { check: "every-read-the-provider-traced-has-a-fact",
      ok: ([ $sessions[] | .session as $s | .facts as $f | $kinds[] as $k
             | (($reads | map(select(.session == $s and .name == $k)) | length)
                <= ($f | map(select(kind(.query) == $k)) | length)) ] | all),
      detail: ("traced provider reads: " + ($reads | length | tostring) + "; facts: " + ([ $sessions[].facts | length ] | add | tostring) + " (facts exceed traced reads where a builder reads through the capabilities directly, or one composed query records a fact per component)") },

    { check: "every-failure-the-provider-traced-has-a-refused-fact-with-the-traced-constructor",
      ok: ([ $sessions[] | .session as $s | .facts as $f
             | ( [ $reads[] | select(.session == $s and .outcome == "failed") | .errorClass ] | sort ) as $classes
             | ( [ $f[] | select(.verdict == "Refused") | .value.refusal | firstword ] ) as $words
             | [ $classes | group_by(.)[] | {c: .[0], n: length} ]
             | all(. as $g | ($words | map(select(. == $g.c)) | length) >= $g.n) ] | all),
      detail: ("traced failure classes: " + ([ $reads[] | select(.outcome == "failed") | .errorClass ] | tostring)) },

    { check: "the-raw-exchanges-in-the-receipt-are-the-exchanges-the-provider-traced",
      ok: ([ $sessions[] | .session as $s
             | ( [ .rawSources[] | select(.call != null) | .call ] | sort )
               == ( [ $http[] | select(.session == $s) | .name ] | sort ) ] | all),
      detail: ("traced exchanges: " + ($http | length | tostring) + "; raw exchanges in the receipt: " + ([ $sessions[].rawSources[] | select(.call != null) ] | length | tostring)) },

    { check: "a-session-without-evidence-made-no-http-exchange",
      ok: ([ $opened[] | .session as $s | select(($sessions | map(.session) | index($s)) == null)
             | ($http | map(select(.session == $s)) | length) == 0 ] | all),
      detail: ("sessions without evidence: " + ([ $opened[] | .session as $s | select(($sessions | map(.session) | index($s)) == null) | $s[-3:] ] | tostring)) }
  ]
