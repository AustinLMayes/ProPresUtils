require 'json'

module BuildSpec
  SCHEMA = JSON.parse(File.read(File.join(__dir__, "schema/build-spec.json")))
  TYPES = {"object" => Hash, "array" => Array, "string" => String, "null" => NilClass}

  module_function

  def errors(spec)
    errs = check(spec, SCHEMA, "$")
    errs.empty? ? cross_errors(spec) : errs
  end

  def check(value, schema, at)
    return check(value, resolve(schema["$ref"]), at) if schema["$ref"]
    return one_of(value, schema["oneOf"], at) if schema["oneOf"]
    return ["#{at}: must be #{schema["const"].inspect}"] if schema.key?("const") && value != schema["const"]
    return ["#{at}: must be one of #{schema["enum"].join(", ")}"] if schema["enum"] && !schema["enum"].include?(value)
    if schema["type"] && Array(schema["type"]).none? { |t| value.is_a?(TYPES[t]) }
      return ["#{at}: must be #{Array(schema["type"]).join(" or ")}"]
    end
    return ["#{at}: must match #{schema["pattern"]}"] if schema["pattern"] && value.is_a?(String) && value !~ /#{schema["pattern"]}/
    case value
    when Hash then object_errors(value, schema, at)
    when Array then array_errors(value, schema, at)
    else []
    end
  end

  def object_errors(value, schema, at)
    props = schema["properties"] || {}
    errs = (schema["required"] || []).reject { |k| value.key?(k) }.map { |k| "#{at}: missing #{k}" }
    errs += (value.keys - props.keys).map { |k| "#{at}: unknown key #{k}" } if schema["additionalProperties"] == false
    errs + value.flat_map { |k, v| props[k] ? check(v, props[k], "#{at}.#{k}") : [] }
  end

  def array_errors(value, schema, at)
    errs = schema["minItems"] && value.size < schema["minItems"] ? ["#{at}: needs at least #{schema["minItems"]}"] : []
    return errs unless schema["items"]
    errs + value.each_with_index.flat_map { |v, i| check(v, schema["items"], "#{at}[#{i}]") }
  end

  def one_of(value, branches, at)
    results = branches.map { |b| check(value, b, at) }
    return [] if results.count(&:empty?) == 1
    return ["#{at}: matches more than one of oneOf"] if results.count(&:empty?) > 1
    results.min_by(&:size)
  end

  def resolve(ref)
    SCHEMA.dig("$defs", ref.delete_prefix("#/$defs/"))
  end

  def cross_errors(spec)
    spec["docs"].each_with_index.flat_map do |doc, i|
      at = "$.docs[#{i}]"
      names = doc["groups"].map { |g| g["name"] }
      errs = names.tally.select { |_, n| n > 1 }.keys.map { |n| "#{at}: group #{n.inspect} defined twice" }
      errs += doc["groups"].select { |g| !g["theme"] && g["slides"].any? { |s| s["kind"] == "scripture" } }
        .map { |g| "#{at}: scripture group #{g["name"].inspect} has no theme" }
      errs += doc["arrangements"].select { |arr| arr["groups"] == names }
        .map { |arr| "#{at}: arrangement #{arr["name"].inspect} only repeats the groups in order, leave it out" }
      errs + doc["arrangements"].flat_map do |arr|
        (arr["groups"] - names).map { |n| "#{at}: arrangement #{arr["name"].inspect} names unknown group #{n.inspect}" }
      end
    end
  end
end
