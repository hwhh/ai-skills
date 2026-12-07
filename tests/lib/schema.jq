# Test-only supported JSON Schema subset; unknown keywords fail closed.
def knownKeys: ["$schema","title","description","type","enum","const","pattern","minLength",
  "maxLength","minimum","minContains","maxContains","minItems","maxItems","required","additionalProperties","properties","items",
  "contains","allOf","oneOf"];
def noUnsupportedKeywords($schema):
  (($schema|type) != "object")
  or (
    (($schema|keys) - knownKeys | length) == 0
    and (($schema|has("properties")|not) or (all($schema.properties|keys[]; noUnsupportedKeywords($schema.properties[.]))))
    and (($schema|has("items")|not) or noUnsupportedKeywords($schema.items))
    and (($schema|has("contains")|not) or noUnsupportedKeywords($schema.contains))
    and (($schema|has("allOf")|not) or (all($schema.allOf[]; noUnsupportedKeywords(.))))
    and (($schema|has("oneOf")|not) or (all($schema.oneOf[]; noUnsupportedKeywords(.))))
  );
def typeMatches($t; $i):
  if $t == "object" then ($i|type) == "object"
  elif $t == "array" then ($i|type) == "array"
  elif $t == "string" then ($i|type) == "string"
  elif $t == "boolean" then ($i|type) == "boolean"
  elif $t == "integer" then ($i|type) == "number" and ($i == ($i|floor))
  elif $t == "number" then ($i|type) == "number"
  elif $t == "null" then $i == null
  else false end;
def validate($schema; $instance):
  (($schema|has("type")|not) or (($schema.type | if type == "array" then . else [.] end) as $t | any($t[]; typeMatches(.; $instance))))
  and (($schema|has("enum")|not) or (($schema.enum|index($instance)) != null))
  and (($schema|has("const")|not) or ($instance == $schema.const))
  and (($schema|has("pattern")|not) or (($instance|type) != "string") or ($instance|test($schema.pattern)))
  and (($schema|has("minLength")|not) or (($instance|type) != "string") or (($instance|length) >= $schema.minLength))
  and (($schema|has("maxLength")|not) or (($instance|type) != "string") or (($instance|length) <= $schema.maxLength))
  and (($schema|has("minimum")|not) or (($instance|type) != "number") or ($instance >= $schema.minimum))
  and (($schema|has("minItems")|not) or (($instance|type) != "array") or (($instance|length) >= $schema.minItems))
  and (($schema|has("maxItems")|not) or (($instance|type) != "array") or (($instance|length) <= $schema.maxItems))
  and (($schema|has("required")|not) or (($instance|type) != "object") or (all($schema.required[]; . as $k | $instance|has($k))))
  and (($schema|has("additionalProperties")|not) or ($schema.additionalProperties != false) or (($instance|type) != "object") or ((($instance|keys) - ($schema.properties // {} | keys)) | length == 0))
  and (($schema|has("properties")|not) or (($instance|type) != "object") or (all($schema.properties|keys[]; . as $k | ($instance|has($k)|not) or validate($schema.properties[$k]; $instance[$k]))))
  and (($schema|has("items")|not) or (($instance|type) != "array") or (all($instance[]; validate($schema.items; .))))
  and (($schema|has("contains")|not) or (($instance|type) != "array") or (([$instance[] | select(validate($schema.contains; .))] | length) as $count | $count >= ($schema.minContains // 1) and (($schema|has("maxContains")|not) or $count <= $schema.maxContains)))
  and (($schema|has("allOf")|not) or (all($schema.allOf[]; validate(.; $instance))))
  and (($schema|has("oneOf")|not) or ((([$schema.oneOf[] | validate(.; $instance)] | map(select(.)))|length) == 1))
;
noUnsupportedKeywords(.) and validate(.; $instance)
