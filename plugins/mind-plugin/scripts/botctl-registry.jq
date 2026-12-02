# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.
#
# Registry check for botctl (see the schema comment in botctl): prints one line per problem, nothing when valid.
def digits: type=="string" and test("^[0-9]+$");
def dateok: type=="string" and (.=="" or test("^[0-9]{4}-[0-9]{2}-[0-9]{2}$"));
def ubok: type=="string" and (test("^gh:[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+:[A-Za-z_][A-Za-z0-9_]*$")
  or test("^gh-org:[A-Za-z0-9_.-]+:[A-Za-z_][A-Za-z0-9_]*$") or test("^manual:.+"));
def urlok: type=="string" and test("^https://([a-z0-9-]+\\.)*(github\\.com|create\\.roblox\\.com|app\\.coderabbit\\.ai|1password\\.com)(/[^ ]*)?$");
# BI19: free text that looks like a secret (the BS3 patterns; an @ is allowed in a username) is refused, as the Mind does.
def secretish: type=="string" and test("(^|[^A-Za-z0-9])(sk-|ghp_|gho_|github_pat_|AKIA|xox)|password|secret=|token=|[A-Za-z0-9+/]{32,}|[Bb][Ee][Aa][Rr][Ee][Rr]\\s+\\S";"");
def probeargs: {"github-app":["app_id","installation_id"],"gh-token":["mode"],"roblox-opencloud":["universe_id"],"http-200":["url"]};
def allow: ["id","platform","kind","purpose","secret","used_by","rotate","rotate_url","probe","old_dies_on_rotate","machine","username","created","status","expires","rotated","history"];
if type!="array" then "registry is not a JSON array" else
 ((.[] | select(type!="object") | "an entry is not an object"),
  (.[] | select(type=="object") | (.id // "?") as $i |
   ((keys - allow)[] | "\($i): unknown field \(.)"),
   (if (.id|type)=="string" and (.id|test("^[a-z0-9][a-z0-9-]{1,62}$")) then empty else "\($i): bad id (need ^[a-z0-9][a-z0-9-]{1,62}$)" end),
   (if ((.platform//"")|IN("roblox","github","coderabbit","other")) then empty else "\($i): unknown platform" end),
   (if ((.kind//"")|IN("github-app-key","api-key","pat","account","install")) then empty else "\($i): unknown kind" end),
   (if ((.purpose//"")|type=="string" and length>0) then empty else "\($i): purpose is empty" end),
   (if ((.purpose // "") | secretish) or ((.machine // "") | secretish) or ((.username // "") | secretish) or ((.used_by // []) | any(type=="string" and startswith("manual:") and secretish)) then "\($i): free text looks like a secret" else empty end),
   (if .kind=="install" then (if has("secret") then "\($i): an install has no secret" else empty end)
    elif ((.secret//"")|type=="string" and test("^op://[^/]+/[^/]+/.+")) then empty else "\($i): secret must be an op:// reference" end),
   (if ((.used_by//[])|type)=="array" then ((.used_by//[])[]|select(ubok|not)|"\($i): bad used_by \(.)") else "\($i): used_by is not an array" end),
   (if ((.rotate//"none")|IN("auto","guided","none")) then empty else "\($i): rotate must be auto, guided or none" end),
   (if has("rotate_url") and (.rotate_url|urlok|not) then "\($i): rotate_url must be https on an allowed host" else empty end),
   (if .rotate=="guided" and ((.rotate_url//"")=="") then "\($i): guided rotation needs rotate_url" else empty end),
   (if has("old_dies_on_rotate") and ((.old_dies_on_rotate|type)!="boolean") then "\($i): old_dies_on_rotate must be true or false" else empty end),
   (if has("machine") and ((.machine|type)!="string") then "\($i): machine must be a string" else empty end),
   (if ((.status//"active")|IN("pending-setup","active","flagged","retired")) then empty else "\($i): bad status" end),
   (if has("expires") and (.expires|dateok|not) then "\($i): expires must be YYYY-MM-DD or empty" else empty end),
   (if has("rotated") and (.rotated|dateok|not) then "\($i): rotated must be YYYY-MM-DD or empty" else empty end),
   (if has("history") and (((.history|type)!="array") or (.history|any(type!="string"))) then "\($i): history must be a list of strings" else empty end),
   (if has("probe") then (.probe as $p | .kind as $k |
      if ($p|type)!="object" or (($p|keys)-["probe","args"]|length)>0 then "\($i): probe must be {probe, args}"
      elif ($p.probe|type)!="string" or (probeargs|has($p.probe)|not) then "\($i): unknown probe"
      else ($p.args//{}) as $a |
        if ($a|type)!="object" or ($a|any(.[];type!="string")) then "\($i): probe args must be an object of strings"
        else (($a|keys) - probeargs[$p.probe] | .[] | "\($i): unknown probe arg \(.)"),
          (if $p.probe=="github-app" and (($a.app_id//"")|digits|not) then "\($i): github-app needs app_id (digits)" else empty end),
          (if $p.probe=="github-app" and ($a|has("installation_id")) and (($a.installation_id)|digits|not) then "\($i): installation_id must be digits" else empty end),
          (if $p.probe=="gh-token" and ($a|has("mode")) and (($a.mode)|IN("user","installation")|not) then "\($i): mode must be user or installation" else empty end),
          (if $p.probe=="roblox-opencloud" and (($a.universe_id//"")|digits|not) then "\($i): roblox-opencloud needs universe_id (digits)" else empty end),
          (if $p.probe=="http-200" and (($a.url//"")|test("^https://[^ ]+$")|not) then "\($i): http-200 needs an https url" else empty end),
          (if $p.probe!="http-200" and $k=="install" then "\($i): this probe needs a secret" else empty end)
        end end) else empty end)),
  ([.[]|select(type=="object")|.id]|group_by(.)|.[]|select(length>1)|"\(.[0]): duplicate id"))
end
