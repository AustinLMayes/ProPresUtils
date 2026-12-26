require 'json'
require 'open3'
require 'base64'
require 'securerandom'
require 'ruby-rtf'

module ProStore
  PYTHON = File.join(__dir__, ".venv/bin/python")
  BRIDGE = File.join(__dir__, "pro_store.py")

  module_function

  def each_presentation(library = nil, kind: "Presentation")
    IO.popen([PYTHON, BRIDGE, "--kind", kind, "read", *library]) do |io|
      io.each_line do |line|
        doc = JSON.parse(line)
        yield doc["path"], doc["value"]
      end
    end
    raise "pro_store.py read failed" unless $?.success?
  end

  def read(kind)
    out, status = Open3.capture2(PYTHON, BRIDGE, "--kind", kind, "read")
    raise "pro_store.py read failed" unless status.success?
    JSON.parse(out.lines.first)["value"]
  end

  def write(docs, kind: "Presentation")
    return if docs.empty?
    input = docs.map { |path, value| JSON.generate({path: path, value: value}) }.join("\n")
    out, status = Open3.capture2(PYTHON, BRIDGE, "--kind", kind, "write", stdin_data: input)
    raise "pro_store.py write failed" unless status.success?
    out.each_line { |line| res = JSON.parse(line); yield res["path"], res["changed"] if block_given? }
  end

  def create(*paths)
    out, status = Open3.capture2(PYTHON, BRIDGE, "create", *paths)
    raise "pro_store.py create failed" unless status.success?
    out.each_line.map { |line| JSON.parse(line) }
  end

  def delete(*paths)
    out, status = Open3.capture2(PYTHON, BRIDGE, "delete", *paths)
    raise "pro_store.py delete failed" unless status.success?
    JSON.parse(out)
  end

  def ids
    out, status = Open3.capture2(PYTHON, BRIDGE, "ids")
    raise "pro_store.py ids failed" unless status.success?
    out.each_line.to_h { |line| doc = JSON.parse(line); [doc["uuid"], doc["path"]] }
  end

  def sync_state
    out, status = Open3.capture2(PYTHON, BRIDGE, "sync")
    raise "pro_store.py sync failed" unless status.success?
    JSON.parse(out)
  end

  def workspace_root
    out, status = Open3.capture2(PYTHON, BRIDGE, "root")
    raise "pro_store.py root failed" unless status.success?
    out.strip
  end

  def changes(path)
    history(path).each_line.map { |line| JSON.parse(line) }
  end

  def presentation_at(path, time)
    JSON.parse(history(path, "--at", time.to_i.to_s))["value"]
  end

  def history(*args)
    out, status = Open3.capture2(PYTHON, BRIDGE, "history", *args)
    raise "pro_store.py history failed" unless status.success?
    out
  end

  def deep_copy(value)
    Marshal.load(Marshal.dump(value))
  end

  def new_uuid
    SecureRandom.uuid.upcase
  end

  def groups(pres)
    pres["cue_group_placements"].select { |node| node.dig("meta", "Kind", "__tag") == "group" }
  end

  def group_uuid(node)
    node.dig("meta", "uuid")
  end

  def group_name(node)
    node.dig("meta", "Kind", "group", "name")
  end

  def cue_ids(node)
    node["children"].map { |child| child.dig("meta", "uuid") }
  end

  def group_node(name, color, application_group_identifier)
    {
      "meta" => {
        "uuid" => new_uuid,
        "Kind" => {"__tag" => "group", "group" => {
          "name" => name, "color" => color, "hot_key" => {"code" => 0},
          "application_group_identifier" => application_group_identifier
        }}
      },
      "children" => []
    }
  end

  def cue_node(cue_id)
    {"meta" => {"uuid" => cue_id, "Kind" => {"__tag" => "cue", "cue" => {}}}, "children" => []}
  end

  def blank_cue
    {
      "uuid" => new_uuid, "name" => nil, "isEnabled" => true, "hot_key" => {"code" => 0},
      "completion_action_type" => 1, "completion_action_uuid" => nil,
      "completion_target_type" => 0, "completion_target_uuid" => nil, "completion_time" => 0.0,
      "actions" => [{
        "uuid" => new_uuid, "name" => "", "isEnabled" => true, "type" => 11,
        "duration" => 0.0, "delay_time" => 0.0, "label" => {"color" => nil, "text" => nil},
        "ActionTypeData" => {"__tag" => "slide", "slide" => {"Slide" => {"__tag" => "presentation", "presentation" => {
          "chord_chart" => nil, "template_guidelines" => [],
          "base_slide" => {
            "uuid" => new_uuid, "elements" => [], "element_build_order_v2" => [], "guidelines" => [],
            "background_color" => {"red" => 1.0, "green" => 1.0, "blue" => 1.0, "alpha" => 1.0},
            "draws_background_color" => false, "size" => {"width" => 1920.0, "height" => 1080.0}
          }
        }}}}
      }]
    }
  end

  def media_action(path, asset_id, width, height, layer: 1)
    {
      "uuid" => new_uuid, "name" => "", "isEnabled" => true, "type" => 2,
      "duration" => 0.0, "delay_time" => 0.0, "label" => {"color" => nil, "text" => nil},
      "ActionTypeData" => {"__tag" => "media", "media" => {
        "layer_type" => layer, "markers" => [], "MediaType" => {"__tag" => "audio", "audio" => {"audio_type" => 0}},
        "element" => {
          "uuid" => new_uuid, "asset_id" => asset_id, "identity_schema_version" => "1",
          "metadata" => {
            "artist" => nil, "information" => nil, "manufacture_name" => nil, "color_format" => 1,
            "manufacture_url" => {"RelativeFilePath" => nil, "platform" => 1, "Storage" => nil},
            "format" => File.extname(path).delete_prefix(".").downcase
          },
          "TypeProperties" => {"__tag" => "image", "image" => {
            "drawing" => {
              "crop_insets" => {"bottom" => 0.0, "right" => 0.0, "left" => 0.0, "top" => 0.0},
              "alpha_type" => 1, "native_rotation" => 0, "scale_alignment" => 0, "selected_effect_preset_uuid" => nil,
              "scale_behavior" => 0, "crop_enable" => false,
              "custom_image_bounds" => {"origin" => {"x" => 0.0, "y" => 0.0}, "size" => {"height" => 0.0, "width" => 0.0}},
              "alpha_inverted" => false, "effects" => [], "custom_image_rotation" => 0.0,
              "flipped_horizontally" => false, "flipped_vertically" => false, "custom_image_aspect_locked" => false,
              "is_blurred" => false, "natural_size" => {"height" => height.to_f, "width" => width.to_f}
            },
            "source" => {"SourceType" => {"__tag" => "file", "file" => {"url" => {
              "Storage" => nil, "platform" => 1,
              "RelativeFilePath" => {"__tag" => "local", "local" => {"root" => 10, "path" => path}}
            }}}},
            "file" => {
              "local_url" => {"RelativeFilePath" => nil, "platform" => 0, "Storage" => nil},
              "remote_properties" => {"procontent" => {"download_identifier" => nil}}
            }
          }}
        }
      }}
    }
  end

  def slide(action)
    action.dig("ActionTypeData", "slide", "Slide", "presentation")
  end

  def cut_transition
    {
      "duration" => 0.0,
      "favorite_uuid" => "22E1DAE1-54DE-44B1-91F0-93C0932091E0",
      "effect" => {
        "uuid" => new_uuid, "name" => "Cut", "render_id" => "AB29D07B-E9E2-4E0A-93BD-AD3EA58120FA",
        "behavior_description" => "Cut.", "category" => "None", "enabled" => false, "variables" => []
      }
    }
  end

  def element_lines(element)
    rtf = element.dig("element", "text", "rtf_data", "$bytes")
    return [] if rtf.nil?
    rtf = decode_unicode(Base64.decode64(rtf)).gsub(/(\\[a-z]+-?\d+)(?=[A-Za-z])/, '\1 ')
    RubyRTF::Parser.new(unknown_control_warning_enabled: false).parse(rtf)
      .sections.slice_after { |s| s[:modifiers][:newline] || s[:modifiers][:paragraph] }
      .map { |line| line.map { |s| s[:text] }.join.strip }.reject(&:empty?)
  end

  def decode_unicode(rtf)
    rtf.force_encoding("UTF-8").gsub(/(?:(?:\\uc0)?\\u-?\d+ ?)+/) do |run|
      run.scan(/\\u(-?\d+)/).map { |(n)| n.to_i % 65536 }.pack("n*").force_encoding("UTF-16BE").encode("UTF-8")
    end
  end

  def cue_text(cue)
    cue["actions"].each do |action|
      next unless (pres_slide = slide(action))
      pres_slide["base_slide"]["elements"].each do |element|
        lines = element_lines(element)
        return lines unless lines.empty?
      end
    end
    nil
  end
end
