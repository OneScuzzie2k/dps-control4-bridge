-- DP-Solutions Control4 HA Bridge v0.8.31
-- Only documented DriverWorks APIs and proxy commands are used.

print("[DPS-C4] driver.lua chunk loading; lifecycle callbacks are being registered")
pcall(function() C4:DebugLog(os.date("%Y-%m-%d %H:%M:%S") .. " [DPS-C4] driver.lua chunk loading") end)

local VERSION = "0.8.31"
local LEARNED_SOURCE_SCHEMA_VERSION = 2
local API_TOKEN_PERSIST_KEY = "ApiTokenV1"
local MAX_REQUEST_BYTES = 65536
FAVOURITE_CONFIRMATION_WINDOW_MS = 10000
local ROOM_VARIABLE_IDS = {1000, 1001, 1002, 1005, 1010, 1011, 1018, 1031, 1056}
FAVOURITE_FEEDBACK_VARIABLES = {
  [1000] = "Current Selected Device", [1001] = "Current Audio Device",
  [1031] = "Media Info", [1056] = "Undocumented room variable"
}
local REMOTE_COMMANDS = {
  play = "PLAY", pause = "PAUSE", stop = "STOP", next = "SKIP_FWD", previous = "SKIP_REV",
  channel_up = "PULSE_CHANNEL_UP", channel_down = "PULSE_CHANNEL_DOWN",
  up = "UP", down = "DOWN", left = "LEFT", right = "RIGHT", select = "ENTER",
  back = "BACK", menu = "MENU"
}
local WATCH_ONLY_REMOTE_COMMANDS = {
  channel_up = true, channel_down = true, up = true, down = true, left = true,
  right = true, select = true, back = true, menu = true
}

local server_port = nil
local property_updates_allowed = false
DPSBridgeRuntime = {active_api_token = nil, updating_api_token_property = false}
local listener_state = "chunk loaded"
local clients, sse_clients = {}, {}
local heartbeat_timer = nil
local hydration_timer = nil
local discovered_rooms, discovered_by_id, discovered_by_display = {}, {}, {}
local exposed_rooms, exposed_by_id, exposed_by_slug = {}, {}, {}
local updating_room_property = false
local updating_source_properties = false
local internal_source_property_values = {}
local learned_sources = {}
local source_invalid_count = 0
local last_startup_attempt = "never"
local last_error = "None"
local current_status = "Driver script loaded"
local last_request_path, last_request_result = "none", "none"
local topology_sources, topology_devices, topology_graph, topology_reverse = {}, {}, {}, {}
local last_source_refresh = "never"
local source_refresh_status = "Not run"
local rooms_scanned, watch_sources_found, listen_sources_found = 0, 0, 0
local live_learned_watch, live_learned_listen = 0, 0
local fallback_watch, fallback_listen, effective_watch, effective_listen = 0, 0, 0, 0
local physical_sources, unique_physical_total, unique_physical_watch, unique_physical_listen = {}, 0, 0, 0
local room_watch_assignments, room_listen_assignments = 0, 0
local topology_graph_node_count, topology_edge_count, topology_route_count, infrastructure_node_count, ambiguous_candidate_count = 0, 0, 0, 0, 0
local source_overrides = {}
local explicit_exposed_ids, exposure_room_by_display = {}, {}
local assignment_room_by_display, assignment_source_by_display = {}, {}
local global_favourites = {}
DPSBridgeRuntime.manual_favourites = {}
DPSBridgeRuntime.discovered_favourites = {}
local online_media_services, online_media_service_count = {}, 0
local tunein_probe_status, tunein_probe_count = "Not run", 0
local last_favourite_dispatch = "None"
favourite_request_sequence = 0
local topology_refresh_running, topology_refresh_duration = false, 0
local topology_refresh_started_at = nil
local recent_commands, recent_room_events = {}, {}
local last_global_command, last_global_command_at, last_global_command_target = "None", "never", "None"
local last_source_selection = "None"
local callback_depth, callback_reentry_count = 0, 0
local last_selection_keys = {}
local last_storm_warning_at = {commands = 0, events = 0}
local last_health_properties_at = 0
local storm_monitoring_active = false
local HEALTH_PROPERTY_NAMES = {
  ["Last Command"] = true, ["Last Command Timestamp"] = true, ["Last Command Target"] = true,
  ["Commands Last 10 Seconds"] = true, ["Room Events Last 10 Seconds"] = true,
  ["Topology Refresh Running"] = true, ["Topology Refresh Duration"] = true,
  ["Active HTTP Clients"] = true, ["Active SSE Clients"] = true,
  ["Callback Re-entry Count"] = true, ["Last Source Selection"] = true
}
local reload_room_configuration

function DPSBridgeRuntime.diagnostic_level()
  local value = Properties and tostring(Properties["Diagnostic Level"] or "Standard") or "Standard"
  if value == "Normal" then value = "Standard" end
  return value
end

function DPSBridgeRuntime.emit_log(message)
  local line = os.date("%Y-%m-%d %H:%M:%S") .. " [DPS-C4] " .. tostring(message)
  print(line)
  pcall(function() C4:DebugLog(line) end)
end

local function log(message)
  if DPSBridgeRuntime.diagnostic_level() == "Verbose" then DPSBridgeRuntime.emit_log(message) end
end

function DPSBridgeRuntime.log_standard(message)
  if DPSBridgeRuntime.diagnostic_level() ~= "Off" then DPSBridgeRuntime.emit_log(message) end
end

local function log_error(message)
  last_error = tostring(message or "unknown error")
  DPSBridgeRuntime.emit_log("ERROR: " .. last_error)
  pcall(function() C4:ErrorLog("[DPS-C4] " .. last_error) end)
  if property_updates_allowed then pcall(function() C4:UpdateProperty("Last Error", last_error) end) end
end

local function update_property(name, value)
  if not property_updates_allowed then
    log("property update deferred until OnDriverLateInit: " .. tostring(name))
    return false
  end
  local ok, err = pcall(function() C4:UpdateProperty(name, tostring(value)) end)
  if not ok then
    last_error = "Unable to update " .. tostring(name) .. ": " .. tostring(err)
    log("ERROR: " .. last_error)
    pcall(function() C4:ErrorLog("[DPS-C4] " .. last_error) end)
  end
  return ok
end

local function set_status(status)
  current_status = tostring(status)
  DPSBridgeRuntime.log_standard("Bridge Status -> " .. current_status)
  update_property("Bridge Status", current_status)
end

function DPSBridgeRuntime.traceback_error(err)
  local trace = debug and debug.traceback and debug.traceback(tostring(err), 2) or tostring(err)
  log_error("exception/stack trace: " .. trace)
  set_status("Error: " .. tostring(err))
  return trace
end

local function protected(stage, callback)
  log(stage .. " - begin")
  local ok, result = xpcall(callback, DPSBridgeRuntime.traceback_error)
  if ok then log(stage .. " - complete") end
  return ok, result
end

local function trim(value)
  return (tostring(value or ""):gsub("^%s+", ""):gsub("%s+$", ""))
end

local function property_value(name, default)
  if type(Properties) ~= "table" or Properties[name] == nil then return default end
  return Properties[name]
end

function DPSBridgeRuntime.valid_api_token(value)
  if type(value) ~= "string" then return false end
  return #value >= 32 and #value <= 256 and value:find("[%c%s]") == nil
end

function DPSBridgeRuntime.persisted_api_token()
  local ok, value = pcall(function() return C4:PersistGetValue(API_TOKEN_PERSIST_KEY, true) end)
  if not ok then error("unable to read persisted API token: " .. tostring(value)) end
  return DPSBridgeRuntime.valid_api_token(value) and value or nil
end

function DPSBridgeRuntime.persist_api_token(value)
  local ok, err = pcall(function() C4:PersistSetValue(API_TOKEN_PERSIST_KEY, value, true) end)
  if not ok then error("unable to persist API token: " .. tostring(err)) end
end

function DPSBridgeRuntime.generate_api_token()
  local one, one_err = C4:UUID("RANDOM")
  local two, two_err = C4:UUID("RANDOM")
  if not one or not two then error(one_err or two_err or "C4:UUID returned no token") end
  local token = (one .. two):gsub("%-", "")
  if not DPSBridgeRuntime.valid_api_token(token) then error("C4:UUID returned an invalid API token") end
  return token
end

function DPSBridgeRuntime.ensure_api_token(force_generate)
  local configured = property_value("API Token", "")
  if DPSBridgeRuntime.valid_api_token(configured) then
    DPSBridgeRuntime.active_api_token = configured
    DPSBridgeRuntime.persist_api_token(configured)
    log("using configured API token; encrypted persisted copy refreshed (value intentionally not logged)")
    return configured, "configured"
  end
  local persisted = not force_generate and DPSBridgeRuntime.persisted_api_token() or nil
  local token, origin = persisted, "persisted"
  if not token then token, origin = DPSBridgeRuntime.generate_api_token(), "generated" end
  DPSBridgeRuntime.active_api_token = token
  DPSBridgeRuntime.persist_api_token(token)
  DPSBridgeRuntime.updating_api_token_property = true
  local ok, err = pcall(function() C4:UpdateProperty("API Token", token) end)
  DPSBridgeRuntime.updating_api_token_property = false
  if not ok then error("unable to display API token property: " .. tostring(err)) end
  if origin == "generated" then
    log("generated and securely persisted a new API token (value intentionally not logged)")
  else
    log("restored API token from encrypted persistence (value intentionally not logged)")
  end
  return token, origin
end

local function slugify(value)
  return string.lower(tostring(value or "")):gsub("[^%w]+", "-"):gsub("^%-+", ""):gsub("%-+$", "")
end

local function count_entries(collection)
  local count = 0
  for _, _ in pairs(collection or {}) do count = count + 1 end
  return count
end

local function current_seconds()
  return os.time()
end

local function prune_activity(items, now)
  local kept = {}
  for _, timestamp in ipairs(items) do
    if now - timestamp < 10 then kept[#kept + 1] = timestamp end
  end
  return kept
end

local function record_activity(kind)
  local now = current_seconds()
  local items = kind == "commands" and recent_commands or recent_room_events
  items = prune_activity(items, now)
  local threshold = kind == "commands" and 10 or 50
  if #items <= threshold then items[#items + 1] = now end
  if kind == "commands" then recent_commands = items else recent_room_events = items end
  if #items > threshold and now - (last_storm_warning_at[kind] or 0) >= 10 then
    last_storm_warning_at[kind] = now
    log("STABILITY WARNING: " .. kind .. " storm detected; " .. tostring(#items) .. " in the last 10 seconds")
  end
  return #items
end

local function activity_count(kind)
  local now = current_seconds()
  if kind == "commands" then
    recent_commands = prune_activity(recent_commands, now)
    return #recent_commands
  end
  recent_room_events = prune_activity(recent_room_events, now)
  return #recent_room_events
end

local function update_health_properties(force)
  local now = current_seconds()
  if not force and now == last_health_properties_at then return end
  last_health_properties_at = now
  update_property("Last Command", last_global_command)
  update_property("Last Command Timestamp", last_global_command_at)
  update_property("Last Command Target", last_global_command_target)
  update_property("Commands Last 10 Seconds", activity_count("commands"))
  update_property("Room Events Last 10 Seconds", activity_count("events"))
  update_property("Topology Refresh Running", topology_refresh_running and "Yes" or "No")
  update_property("Topology Refresh Duration", tostring(topology_refresh_duration) .. " seconds")
  update_property("Active HTTP Clients", count_entries(clients))
  update_property("Active SSE Clients", count_entries(sse_clients))
  update_property("Callback Re-entry Count", callback_reentry_count)
  update_property("Last Source Selection", last_source_selection)
end

local function json_encode(value)
  local encoded = C4:JsonEncode(value, false, true)
  return encoded or '{"error":"json_encode_failed"}'
end

function DPSBridgeRuntime.json_decode(value)
  if not value or value == "" then return {} end
  local decoded = C4:JsonDecode(value)
  return type(decoded) == "table" and decoded or {}
end

local function safe_raw_value(value)
  if type(value) ~= "table" then return tostring(value) end
  local fields, count = {}, 0
  for key, item in pairs(value) do
    count = count + 1
    if count <= 12 then fields[#fields + 1] = tostring(key) .. "=" .. tostring(item) end
  end
  table.sort(fields)
  if count > 12 then fields[#fields + 1] = "..." end
  return "{" .. table.concat(fields, ";") .. "}"
end

local function sanitise_list_value(value, fallback)
  local result = trim(value):gsub("[,\r\n]", " "):gsub("%s+", " ")
  if result == "" then result = fallback end
  return tostring(result or "Unknown")
end

function DPSBridgeRuntime.ipv4_number(address)
  local a, b, c, d = tostring(address or ""):match("^(%d+)%.(%d+)%.(%d+)%.(%d+)$")
  a, b, c, d = tonumber(a), tonumber(b), tonumber(c), tonumber(d)
  if not a or a > 255 or b > 255 or c > 255 or d > 255 then return nil end
  return ((a * 256 + b) * 256 + c) * 256 + d
end

function DPSBridgeRuntime.ip_allowed(address)
  local rule = trim(Properties["Allowed Client IPv4/CIDR"])
  if rule == "" then return true end
  local network, bits = rule:match("^([^/]+)/(%d+)$")
  if not network then return address == rule end
  bits = tonumber(bits)
  local ipn, netn = DPSBridgeRuntime.ipv4_number(address), DPSBridgeRuntime.ipv4_number(network)
  if not ipn or not netn or bits < 0 or bits > 32 then return false end
  local block = 2 ^ (32 - bits)
  return math.floor(ipn / block) == math.floor(netn / block)
end

local function property_enabled(name, expected)
  return tostring(Properties[name] or "") == expected
end

local function room_get_variable(room, variable_id)
  if not variable_id then return nil end
  return C4:GetDeviceVariable(room.id, variable_id)
end

local function room_get_named_variable(room, name, fallback_id)
  return room_get_variable(room, room.variable_ids[name] or fallback_id)
end

local function truthy(value)
  local normalized = string.lower(trim(value))
  return not (normalized == "" or normalized == "0" or normalized == "false" or normalized == "off")
end

local function safe_device_name(device_id)
  device_id = tonumber(device_id)
  if not device_id or device_id <= 0 then return nil end
  local ok, name = pcall(function() return C4:GetDeviceDisplayName(device_id) end)
  name = ok and trim(name) or ""
  return name ~= "" and name or nil
end

function DPSBridgeRuntime.find_room(selector, exposed_only)
  local value = string.lower(trim(selector))
  local by_id = exposed_only and exposed_by_id or discovered_by_id
  local by_slug = exposed_only and exposed_by_slug or nil
  local numeric = tonumber(value)
  if numeric and by_id[numeric] then return by_id[numeric] end
  if by_slug and by_slug[value] then return by_slug[value] end
  local rooms = exposed_only and exposed_rooms or discovered_rooms
  for _, room in ipairs(rooms) do
    if string.lower(room.name) == value or string.lower(room.display or "") == value or
        string.lower(room.slug or "") == value then return room end
  end
  return nil
end

local function learned_key(room_id, kind, device_id)
  return tostring(room_id) .. "|" .. tostring(kind) .. "|" .. tostring(device_id)
end

local function safe_source_label(value, fallback)
  local label = trim(value):gsub("[|;\r\n]", " "):gsub("%s+", " ")
  return label ~= "" and label or fallback
end

local ORIGIN_PRIORITY = {legacy = 1, manual = 2, live_learned = 3, binding_topology = 4}

local function normalise_source_origin(origin)
  local value = string.lower(trim(origin)):gsub("[%s_]+", "_")
  if value == "binding_topology" then return "binding_topology" end
  if value:find("learn", 1, true) or value:find("current_room", 1, true) then return "live_learned" end
  if value:find("room_source", 1, true) or value == "manual" then return "manual" end
  return "legacy"
end

local function apply_source_origin(item, origin)
  origin = normalise_source_origin(origin)
  item.provenance = item.provenance or {}
  item.provenance[origin] = true
  if not item.origin or (ORIGIN_PRIORITY[origin] or 0) > (ORIGIN_PRIORITY[item.origin] or 0) then item.origin = origin end
  if origin == "binding_topology" then
    item.routable = true
    item.route_evidence = "documented AV binding path reaches room endpoint"
  elseif origin == "live_learned" and not item.routable then
    item.routable = true
    item.route_evidence = "observed in live room selected-source feedback"
  elseif item.routable == nil then
    item.routable = false
    item.route_evidence = "configured fallback; topology not proven"
  end
end

local ALLOWED_SOURCE_CLASSES = {
  physical_source = true, logical_source = true, media_service = true, favourite_group = true,
  infrastructure = true, endpoint = true, receiver_service = true, unknown = true
}

local function topology_verbose()
  return property_enabled("Diagnostic Level", "Verbose")
end

local function load_source_overrides()
  source_overrides = {}
  for row in tostring(Properties["Source Classification Overrides"] or ""):gmatch("[^;\r\n]+") do
    local fields = {}
    for value in row:gmatch("[^|]+") do fields[#fields + 1] = trim(value) end
    local proxy_id, classification = tonumber(fields[1]), string.lower(fields[2] or "")
    local kinds = string.lower(fields[3] or "")
    if proxy_id and proxy_id > 0 and ALLOWED_SOURCE_CLASSES[classification] then
      source_overrides[proxy_id] = {
        classification = classification, kinds = kinds,
        hidden = string.lower(fields[4] or "") == "hidden",
        display_name = safe_source_label(fields[5], "")
      }
    else
      log("invalid source classification override: " .. row)
    end
  end
end

local function has_context(context, values)
  for _, value in ipairs(values) do if context:find(value, 1, true) then return true end end
  return false
end

function DPSBridgeRuntime.is_media_helper(proxy_type, metadata)
  metadata = metadata or {}
  if metadata.node_classification == "media_service" or metadata.classification == "media_service" then return true end
  local role = string.lower(tostring(proxy_type or "")):gsub("[^%w]", "")
  return role:find("mediaservice", 1, true) ~= nil or
    role:find("channellist", 1, true) ~= nil or role:find("contentprovider", 1, true) ~= nil
end

function DPSBridgeRuntime.is_receiver_owned_service_child(metadata)
  metadata = metadata or {}
  local device_id = tonumber(metadata.device_id or metadata.proxy_id or metadata.id)
  local owner_id = tonumber(metadata.owner_device_id or metadata.parent_device_id)
  if metadata.is_child_proxy ~= true and (not owner_id or owner_id == device_id) then return false end
  local owner = owner_id and topology_devices[owner_id] or nil
  local owner_context = string.lower(table.concat({
    tostring(metadata.owner_driver or ""), tostring(metadata.owner_proxy_type or ""),
    tostring(metadata.owner_model or ""), tostring(metadata.owner_classification or ""),
    tostring(owner and owner.driver or ""), tostring(owner and owner.proxy_type or ""),
    tostring(owner and owner.model or ""), tostring(owner and owner.node_classification or "")
  }, " "))
  return has_context(owner_context, {"receiver", "amplifier", "avreceiver", " av receiver", " avr ", "receiver_service"})
end

function DPSBridgeRuntime.downstream_binding_semantics(kind, metadata)
  local input_edges, output_edges, binding_types, binding_names = 0, 0, {}, {}
  local declared_outputs = tonumber((metadata or {}).declared_av_outputs)
  if declared_outputs == nil then declared_outputs = tonumber((metadata or {}).av_outputs or 0) end
  for _, edge in ipairs((metadata or {}).downstream_edges or {}) do
    local binding_type = string.lower(tostring(edge.binding_type or ""))
    if binding_type:find(tostring(kind or ""), 1, true) then
      binding_types[#binding_types + 1] = tostring(edge.binding_type or "")
      binding_names[#binding_names + 1] = tostring(edge.binding_name or "")
      -- binding_type is semantic; discovery_direction/observed_directions only
      -- describe how the relationship was enumerated and cannot redefine it.
      if binding_type == string.lower(tostring(kind or "")) .. "_output" then
        output_edges = output_edges + 1
      end
      if binding_type == string.lower(tostring(kind or "")) .. "_input" then
        input_edges = input_edges + 1
      end
    end
  end
  -- Observed binding semantics are authoritative. Mixed semantic evidence retains the
  -- source because an explicit source-output edge exists; an input-only route
  -- is a receiver service/input even when generic driver metadata declares AV
  -- outputs. Declared capability is used only when the graph is undecidable.
  if output_edges > 0 then
    return "source_output", input_edges, output_edges, binding_types, binding_names, declared_outputs
  end
  if input_edges > 0 then
    return "receiver_input_only", input_edges, output_edges, binding_types, binding_names, declared_outputs
  end
  if declared_outputs > 0 then
    return "source_output_fallback", input_edges, output_edges, binding_types, binding_names, declared_outputs
  end
  return "unknown", input_edges, output_edges, binding_types, binding_names, declared_outputs
end

function DPSBridgeRuntime.provider_style_media_service_evidence(kind, driver, metadata)
  metadata = metadata or {}
  local driver_name = string.lower(trim(driver)):gsub("\\", "/"):match("([^/]+)$") or ""
  local semantics, input_edges, output_edges =
    DPSBridgeRuntime.downstream_binding_semantics(kind, metadata)
  local media_service_driver = driver_name == "media_service.c4i"
  local provider_style_listen_input = kind == "listen" and semantics == "receiver_input_only" and
    input_edges > 0 and output_edges == 0
  local room_route_present = metadata.room_route_present == true
  return media_service_driver, provider_style_listen_input, room_route_present
end

function DPSBridgeRuntime.dual_kind_receiver_service_evidence(device_id, graph, reverse, metadata)
  graph, reverse, metadata = graph or {}, reverse or {}, metadata or {}
  local watch_targets, listen_targets, watch_seen, listen_seen = {}, {}, {}, {}
  local upstream_watch_present, upstream_listen_present = false, false
  for _, edge in ipairs(graph[tonumber(device_id)] or {}) do
    local binding_type, target_id = string.lower(tostring(edge.binding_type or "")), tonumber(edge.consumer)
    if binding_type == "watch_output" and target_id and not watch_seen[target_id] then
      watch_seen[target_id], watch_targets[#watch_targets + 1] = true, target_id
    elseif binding_type == "listen_output" and target_id and not listen_seen[target_id] then
      listen_seen[target_id], listen_targets[#listen_targets + 1] = true, target_id
    end
  end
  for _, edge in ipairs(reverse[tonumber(device_id)] or {}) do
    local binding_type = string.lower(tostring(edge.binding_type or ""))
    if binding_type:find("watch_", 1, true) == 1 then upstream_watch_present = true end
    if binding_type:find("listen_", 1, true) == 1 then upstream_listen_present = true end
  end
  table.sort(watch_targets)
  table.sort(listen_targets)
  local same_receiver_target, common_receiver_targets = false, {}
  for _, target_id in ipairs(watch_targets) do
    if listen_seen[target_id] then
      local target = topology_devices[target_id] or {}
      local target_role = string.lower(table.concat({
        tostring(target.driver or ""), tostring(target.proxy_type or ""),
        tostring(target.model or ""), tostring(target.node_classification or "")
      }, " "))
      if target.node_classification == "receiver_service" or
          has_context(target_role, {"receiver", "amplifier", "avreceiver", " avr ", "receiver_service"}) then
        same_receiver_target = true
        common_receiver_targets[#common_receiver_targets + 1] = target_id
      end
    end
  end
  local candidate_role = string.lower(table.concat({
    tostring(metadata.driver or ""), tostring(metadata.proxy_type or "")
  }, " "))
  local service_capable = has_context(candidate_role, {
    "media_player", "media player", "mediaplayer", "media_service", "media service", "mediaservice"
  })
  return {
    dual_kind_receiver_service_child = service_capable and not upstream_watch_present and
      not upstream_listen_present and #watch_targets > 0 and #listen_targets > 0 and same_receiver_target,
    watch_output_targets = watch_targets,
    listen_output_targets = listen_targets,
    same_receiver_target = same_receiver_target,
    common_receiver_targets = common_receiver_targets,
    upstream_watch_present = upstream_watch_present,
    upstream_listen_present = upstream_listen_present
  }
end

function DPSBridgeRuntime.classify_source(kind, name, driver, proxy_type, metadata, origin)
  metadata = metadata or {}
  local device_id = tonumber(metadata.device_id or metadata.proxy_id or metadata.id)
  local override = device_id and source_overrides[device_id] or nil
  if override then
    local enabled = override.kinds == "" or override.kinds == "both" or override.kinds == kind
    local eligible = enabled and
      (override.classification == "physical_source" or override.classification == "logical_source" or
       override.classification == "media_service" or override.classification == "favourite_group")
    return override.classification, eligible, "manual classification override", "manual_override",
      eligible and not override.hidden
  end
  if metadata.classification and ALLOWED_SOURCE_CLASSES[metadata.classification] then
    return metadata.classification, metadata.source_eligible == true,
      metadata.classification_reason or "pre-classified topology candidate", metadata.confidence or "derived",
      metadata.default_visible ~= false and metadata.source_eligible == true
  end
  local context = string.lower(table.concat({
    tostring(name or ""), tostring(driver or ""), tostring(proxy_type or ""),
    tostring(metadata.model or ""), tostring(metadata.binding_context or "")
  }, " "))
  -- Driver/proxy capability must not inherit input labels from the binding
  -- context: a receiver with a "Cable" input is still a receiver, while a
  -- satellite.c4i proxy remains a selectable source even when its proxy role
  -- also resembles a receiver and it has both incoming and outgoing edges.
  local capability_context = string.lower(table.concat({
    tostring(name or ""), tostring(driver or ""), tostring(proxy_type or ""),
    tostring(metadata.model or "")
  }, " "))
  local driver_role_context = string.lower(table.concat({tostring(driver or ""), tostring(proxy_type or "")}, " "))
  local downstream_semantics = DPSBridgeRuntime.downstream_binding_semantics(kind, metadata)
  local media_service_driver, provider_style_listen_input, room_route_present =
    DPSBridgeRuntime.provider_style_media_service_evidence(kind, driver, metadata)
  if device_id == 100002 or context:find("digital media", 1, true) then
    return "infrastructure", false, "Control4 Digital Media routing layer", "strong", false
  end
  if context:find("tunein", 1, true) then
    return "media_service", kind == "listen", "TuneIn media-service proxy/bindings", "strong", kind == "listen"
  end
  if media_service_driver and provider_style_listen_input and room_route_present then
    return "media_service", true, "provider-style media service relationship", "strong", true
  end
  if DPSBridgeRuntime.is_media_helper(proxy_type, metadata) then
    return "media_service", kind == "listen",
      kind == "listen" and "media-service provider proxy" or
        "media-service/helper proxy is traversable but not a selectable Watch source",
      "strong", kind == "listen"
  end
  if has_context(context, {"matrix", "avswitch", "av switch", "switcher", "virtual amp", "digital audio server", "digital audio client", "network file storage", " nfs"}) then
    return "infrastructure", false, "switching/storage/distribution infrastructure", "strong", false
  end
  if has_context(context, {"roomdevice", " endpoint", "room endpoint", "audio endpoint", "video endpoint", "hdmi output"}) then
    return "endpoint", false, "room or AV endpoint", "strong", false
  end
  if has_context(context, {"ea-", "ea controller", "hc-", "control4 controller", "controller audio"}) then
    return "infrastructure", false, "Control4 controller infrastructure", "strong", false
  end
  if has_context(context, {"television", " tv proxy", "projector", "display endpoint"}) then
    return "endpoint", false, "display endpoint", "medium", false
  end
  if metadata.dual_kind_receiver_service_child == true then
    if kind == "listen" then
      return "logical_source", true, "dual-kind receiver Listen service child", "strong", true
    end
    if kind == "watch" then
      return "receiver_service", false, "dual-kind receiver service child", "strong", false
    end
  end
  local receiver_owned_service_child = DPSBridgeRuntime.is_receiver_owned_service_child(metadata) or
    (downstream_semantics == "receiver_input_only" and
      has_context(driver_role_context, {"media_player", "media player", "mediaplayer"}))
  if receiver_owned_service_child then
    if kind == "listen" then
      return "logical_source", true, "receiver-owned Listen service child", "strong", true
    end
    return "receiver_service", false,
      "receiver-owned service child is not a standalone Watch source", "strong", false
  end
  if has_context(capability_context, {
      "satellite", "cable box", "set top", "settop", "media_player", "media player", "mediaplayer",
      "apple tv", "playstation", "xbox", "blu-ray", "bluray", "dvd", "roku", "fire tv", "disc player"
    }) then
    return "physical_source", true, "recognised source proxy/driver capability", "strong", true
  end
  if has_context(context, {"receiver", "amplifier", " avr ", "tuner input"}) then
    return "receiver_service", false, "receiver/amplifier service or intermediate", "strong", false
  end
  if metadata.upstream_media_helper == true and tonumber(metadata.av_outputs or 0) > 0 then
    return "physical_source", true,
      "downstream AV source boundary fed by a non-selectable media helper", "strong", true
  end
  if has_context(context, {"media player", "mediaplayer"}) then
    return "logical_source", true, "media-player proxy capability", "medium", true
  end
  if has_context(context, {"media service", "mediaservice", "media_service",
      "music service", "streaming service", "online media"}) then
    return "media_service", kind == "listen", "media-service capability", "medium", kind == "listen"
  end
  if tonumber(metadata.graph_in or 0) > 0 and tonumber(metadata.graph_out or 0) == 0 then
    return "endpoint", false, "terminal AV graph position", "medium", false
  end
  if tonumber(metadata.graph_in or 0) > 0 and tonumber(metadata.graph_out or 0) > 0 then
    return "infrastructure", false, "intermediate AV graph position", "medium", false
  end
  if origin == "live_learned" then
    return "logical_source", true, "observed as selected source in live room variables", "confirmed_selected", true
  end
  if origin == "manual" or origin == "legacy" then
    return "logical_source", true, "explicitly configured source fallback", "configured", true
  end
  return "unknown", false, "routable provider lacks source eligibility evidence", "ambiguous", false
end

local function media_service_identity(metadata)
  metadata = metadata or {}
  local device_id = tonumber(metadata.device_id or metadata.proxy_id or metadata.id)
  if device_id == 100002 then return nil end
  local name = trim(metadata.control4_name or metadata.name)
  local context = string.lower(table.concat({
    name, tostring(metadata.driver or ""), tostring(metadata.proxy_type or ""),
    tostring(metadata.binding_context or "")
  }, " "))
  if context:find("tunein", 1, true) then return "tunein", "TuneIn" end
  if context:find("amazon music", 1, true) then return "amazon-music", "Amazon Music" end
  local compact_context = context:gsub("[^%w]", "")
  local classification = metadata.classification or metadata.node_classification
  if classification == "media_service" or classification == "favourite_group" or
      compact_context:find("mediaservice", 1, true) then
    if name == "" then name = "Online Media Service " .. tostring(device_id or "unknown") end
    return slugify(name), name
  end
  return nil
end

local function add_source(room, kind, device_id, origin, friendly_label, metadata)
  if not room or (kind ~= "watch" and kind ~= "listen") then return false end
  device_id = tonumber(device_id)
  local source_override = device_id and source_overrides[device_id] or nil
  if source_override and source_override.kinds ~= "" and source_override.kinds ~= "both" and
      source_override.kinds ~= kind then return true, false end
  if source_override and source_override.classification ~= "physical_source" and
      source_override.classification ~= "logical_source" and source_override.classification ~= "media_service" and
      source_override.classification ~= "favourite_group" then return true, false end
  local device_name = safe_device_name(device_id)
  if not device_name then return false end
  local name = safe_source_label(friendly_label, device_name)
  for _, item in ipairs(room.sources[kind]) do
    if item.device_id == device_id then
      if friendly_label and trim(friendly_label) ~= "" then item.name, item.friendly_name = name, name end
      if metadata then
        for key, value in pairs(metadata) do if value ~= nil and key ~= "route" then item[key] = value end end
      end
      apply_source_origin(item, origin)
      item.classification, item.source_eligible, item.classification_reason, item.confidence, item.default_visible =
        DPSBridgeRuntime.classify_source(kind, item.name, item.driver, item.proxy_type, item, origin)
      if source_override and source_override.display_name ~= "" and origin == "binding_topology" then
        item.name, item.friendly_name = source_override.display_name, source_override.display_name
      end
      if normalise_source_origin(origin) == "live_learned" then
        item.live_selected, item.confidence = true, "confirmed_selected"
      end
      item.physical_source_id = tostring(item.physical_source_id or device_id)
      return true, false
    end
  end
  local item = {
    name = name, friendly_name = name, control4_name = device_name,
    device_id = device_id, proxy_id = device_id, room_id = room.id,
    room_name = room.name, source_kind = kind
  }
  for key, value in pairs(metadata or {}) do if value ~= nil and key ~= "route" then item[key] = value end end
  apply_source_origin(item, origin)
  item.classification, item.source_eligible, item.classification_reason, item.confidence, item.default_visible =
    DPSBridgeRuntime.classify_source(kind, item.name, item.driver, item.proxy_type, item, origin)
  if source_override and source_override.display_name ~= "" and origin == "binding_topology" then
    item.name, item.friendly_name = source_override.display_name, source_override.display_name
  end
  if normalise_source_origin(origin) == "live_learned" then
    item.live_selected, item.confidence = true, "confirmed_selected"
  end
  item.physical_source_id = tostring(item.physical_source_id or device_id)
  room.sources[kind][#room.sources[kind] + 1] = item
  log("source resolved: room=" .. room.name .. " kind=" .. kind .. " device_id=" .. tostring(device_id) ..
    " friendly_name=" .. name .. " proxy_name=" .. device_name .. " origin=" .. tostring(origin))
  return true, true
end

local function mark_source_assignment(room, kind, device_id, marker)
  for _, source in ipairs((room.sources or {})[kind] or {}) do
    if tonumber(source.device_id) == tonumber(device_id) then
      source[marker] = true
      return source
    end
  end
  return nil
end


local function rebuild_physical_source_inventory()
  physical_sources, unique_physical_total, unique_physical_watch, unique_physical_listen = {}, 0, 0, 0
  room_watch_assignments, room_listen_assignments = 0, 0
  local watch_ids, listen_ids = {}, {}
  for _, room in ipairs(discovered_rooms) do
    for _, kind in ipairs({"watch", "listen"}) do
      for _, source in ipairs(room.sources[kind]) do
        if kind == "watch" then room_watch_assignments = room_watch_assignments + 1
        else room_listen_assignments = room_listen_assignments + 1 end
        local physical_key = tostring(source.physical_source_id or source.device_id)
        local physical = physical_sources[physical_key]
        if not physical then
          physical = {
            physical_source_id = physical_key, proxy_id = source.device_id,
            source_kind = kind, kinds = {}, control4_name = source.control4_name, proxy_type = source.proxy_type,
            driver = source.driver, model = source.model, classification = source.classification,
            source_eligible = source.source_eligible, classification_reason = source.classification_reason, confidence = source.confidence,
            available_rooms = {}, room_ids = {}, assignments = {}
          }
          physical_sources[physical_key] = physical
          unique_physical_total = unique_physical_total + 1
        end
        physical.kinds[kind] = true
        if kind == "watch" then watch_ids[physical_key] = true else listen_ids[physical_key] = true end
        if not physical.room_ids[tostring(room.id)] then
          physical.room_ids[tostring(room.id)] = true
          physical.available_rooms[#physical.available_rooms + 1] = {id = tostring(room.id), name = room.name}
        end
        physical.assignments[#physical.assignments + 1] = {
          room_id = tostring(room.id), room_name = room.name, source_kind = kind,
          routable = source.routable == true, route_hops = source.route_hops,
          origin = source.origin, provenance = source.provenance, confidence = source.confidence,
          enabled = true
        }
        source.available_rooms = physical.available_rooms
      end
    end
  end
  for _, physical in pairs(physical_sources) do
    table.sort(physical.available_rooms, function(a, b) return string.lower(a.name) < string.lower(b.name) end)
    physical.room_ids = nil
    local kinds = {}
    for kind, _ in pairs(physical.kinds) do kinds[#kinds + 1] = kind end
    table.sort(kinds)
    physical.kinds = kinds
  end
  unique_physical_watch, unique_physical_listen = count_entries(watch_ids), count_entries(listen_ids)
  update_property("Unique Physical/Logical Sources", unique_physical_total)
  update_property("Unique Physical Watch Sources", unique_physical_watch)
  update_property("Unique Physical Listen Sources", unique_physical_listen)
  update_property("Room/Watch Assignments", room_watch_assignments)
  update_property("Room/Listen Assignments", room_listen_assignments)
end

local function persist_learned_sources()
  local entries = {}
  for _, item in pairs(learned_sources) do entries[#entries + 1] = item end
  table.sort(entries, function(a, b)
    return learned_key(a.room_id, a.kind, a.device_id) < learned_key(b.room_id, b.kind, b.device_id)
  end)
  local envelope = {schema_version = LEARNED_SOURCE_SCHEMA_VERSION, entries = entries}
  local ok, err = pcall(function() C4:PersistSetValue("LearnedSourcesV1", json_encode(envelope), false) end)
  if not ok then log_error("Unable to persist learned sources: " .. tostring(err)) end
end

local function parse_legacy_learned_rows(raw)
  local entries = {}
  for row in tostring(raw or ""):gmatch("[^;\r\n]+") do
    local room_id, kind, device_id, label = row:match("^%s*([^|]+)|([^|]+)|([^|]+)|?(.*)%s*$")
    if tonumber(room_id) and (trim(kind) == "watch" or trim(kind) == "listen") and tonumber(device_id) then
      entries[#entries + 1] = {
        room_id = tonumber(room_id), kind = trim(kind), device_id = tonumber(device_id), label = trim(label)
      }
    end
  end
  return entries
end

local function decode_persisted_learned_sources(raw)
  if raw == nil then return {}, "empty", false, true end
  local decoded, schema, migrated = raw, "table", false
  if type(raw) == "string" then
    local text = trim(raw)
    if text == "" then return {}, "empty", false, true end
    local ok, value = pcall(function() return C4:JsonDecode(text) end)
    if ok and value ~= nil then
      decoded, schema = value, "legacy_json"
      if type(decoded) == "string" then
        local nested_ok, nested = pcall(function() return C4:JsonDecode(decoded) end)
        if nested_ok and nested ~= nil then decoded, schema = nested, "double_encoded_json" end
      end
    else
      local rows = parse_legacy_learned_rows(text)
      if #rows > 0 then return rows, "legacy_delimited", true, true end
      return {}, "malformed", false, false
    end
  end
  if type(decoded) ~= "table" then return {}, "malformed", false, false end
  if decoded.schema_version ~= nil then
    schema = "v" .. tostring(decoded.schema_version)
    if type(decoded.entries) ~= "table" then return {}, schema, false, false end
    return decoded.entries, schema, tonumber(decoded.schema_version) ~= LEARNED_SOURCE_SCHEMA_VERSION, true
  end
  if type(decoded.entries) == "table" then
    return decoded.entries, "legacy_envelope", true, true
  end
  return decoded, schema, true, true
end

local function load_learned_sources()
  learned_sources = {}
  local ok, raw = pcall(function() return C4:PersistGetValue("LearnedSourcesV1") end)
  if not ok then log("persisted source decode result=read_failed; retained configured fallbacks") return end
  local entries, schema, migrate, decode_ok = decode_persisted_learned_sources(raw)
  local migrated_count, invalid_count = 0, 0
  for _, item in pairs(entries) do
    if type(item) == "table" then
      local room_id = tonumber(item.room_id or item.roomId or item.room)
      local kind = string.lower(trim(item.kind or item.source_kind or item.sourceKind))
      local device_id = tonumber(item.device_id or item.deviceId or item.proxy_id or item.proxyId)
      if room_id and device_id and device_id > 0 and (kind == "watch" or kind == "listen") then
        item.room_id, item.kind, item.device_id = room_id, kind, device_id
        item.label = safe_source_label(item.label or item.name or item.friendly_name,
          safe_device_name(device_id) or "Source " .. tostring(device_id))
        learned_sources[learned_key(room_id, kind, device_id)] = {
          room_id = room_id, kind = kind, device_id = device_id, label = item.label
        }
        migrated_count = migrated_count + 1
      else invalid_count = invalid_count + 1 end
    else invalid_count = invalid_count + 1 end
  end
  log("persisted source schema version=" .. tostring(schema))
  log("persisted source decode result=" .. (decode_ok and "accepted" or "malformed"))
  log("persisted source migrated entries count=" .. tostring(migrated_count))
  log("persisted source invalid entries count=" .. tostring(invalid_count))
  if not decode_ok then
    pcall(function() C4:PersistSetValue("LearnedSourcesMalformedBackup", tostring(raw or ""), false) end)
    log("malformed learned-source value backed up; configured and live-room fallbacks retained")
    persist_learned_sources()
  elseif migrate then
    persist_learned_sources()
    log("persisted learned sources migrated and rewritten as schema v" .. tostring(LEARNED_SOURCE_SCHEMA_VERSION))
  end
end

local function update_source_resolution_status()
  watch_sources_found, listen_sources_found = 0, 0
  live_learned_watch, live_learned_listen = 0, 0
  fallback_watch, fallback_listen, effective_watch, effective_listen = 0, 0, 0, 0
  for _, room in ipairs(discovered_rooms) do
    for _, kind in ipairs({"watch", "listen"}) do
      for _, source in ipairs(room.sources[kind]) do
        if kind == "watch" then effective_watch = effective_watch + 1 else effective_listen = effective_listen + 1 end
        local provenance = source.provenance or {}
        if provenance.binding_topology then
          if kind == "watch" then watch_sources_found = watch_sources_found + 1 else listen_sources_found = listen_sources_found + 1 end
        elseif provenance.live_learned then
          if kind == "watch" then live_learned_watch = live_learned_watch + 1 else live_learned_listen = live_learned_listen + 1 end
        else
          if kind == "watch" then fallback_watch = fallback_watch + 1 else fallback_listen = fallback_listen + 1 end
        end
      end
    end
  end
  local status = "Effective Watch=" .. tostring(effective_watch) .. ", Listen=" .. tostring(effective_listen) ..
    "; Topology=" .. tostring(watch_sources_found) .. "/" .. tostring(listen_sources_found) ..
    "; Live-learned=" .. tostring(live_learned_watch) .. "/" .. tostring(live_learned_listen) ..
    "; Manual/legacy=" .. tostring(fallback_watch) .. "/" .. tostring(fallback_listen)
  if source_invalid_count > 0 then status = status .. "; " .. tostring(source_invalid_count) .. " invalid" end
  update_property("Source Resolution Status", status)
  update_property("Watch Sources Found", watch_sources_found)
  update_property("Listen Sources Found", listen_sources_found)
  update_property("Live-learned Sources", "Watch=" .. tostring(live_learned_watch) .. "; Listen=" .. tostring(live_learned_listen))
  update_property("Manual/Legacy Sources", "Watch=" .. tostring(fallback_watch) .. "; Listen=" .. tostring(fallback_listen))
  update_property("Effective Sources", "Watch=" .. tostring(effective_watch) .. "; Listen=" .. tostring(effective_listen))
  log("WHOLE-HOME COUNTS CONTROL4_ROOMS_DISCOVERED=" .. tostring(#discovered_rooms) ..
    " CONTROL4_ROOMS_SCANNED=" .. tostring(rooms_scanned) .. " HA_ROOMS_EXPOSED=" .. tostring(#exposed_rooms))
  for _, room in ipairs(discovered_rooms) do
    log("ROOM SOURCE COUNTS room=" .. room.name .. " id=" .. tostring(room.id) ..
      " Watch=" .. tostring(#(room.sources.watch or {})) .. " Listen=" .. tostring(#(room.sources.listen or {})))
  end
  source_refresh_status = "Completed: devices scanned=" .. tostring(count_entries(topology_devices)) ..
    ", graph nodes=" .. tostring(topology_graph_node_count) ..
    ", AV edges=" .. tostring(topology_edge_count) .. ", routes=" .. tostring(topology_route_count) ..
    "; eligible topology Watch=" .. tostring(watch_sources_found) .. ", Listen=" .. tostring(listen_sources_found) ..
    "; effective Watch=" .. tostring(effective_watch) .. ", Listen=" .. tostring(effective_listen) ..
    "; infrastructure=" .. tostring(infrastructure_node_count) .. ", ambiguous=" .. tostring(ambiguous_candidate_count)
  update_property("Source Refresh Status", source_refresh_status)
  log("source-resolution status: " .. status)
  log("source inventory reconciliation finished: " .. source_refresh_status)
end

local function is_configured_favourite_provider(label)
  label = string.lower(trim(label))
  for row in tostring(Properties["Favourites"] or ""):gmatch("[^;\r\n]+") do
    local fields = {}
    for value in row:gmatch("[^|]+") do fields[#fields + 1] = trim(value) end
    local provider = #fields >= 4 and fields[3] or (#fields >= 3 and fields[2] or "")
    if string.lower(provider) == label then return true end
  end
  return false
end

local function learn_active_source(room, kind, device_id)
  device_id = tonumber(device_id)
  local device_name = safe_device_name(device_id)
  if not device_name then return false end
  local is_digital_media = device_id == 100002 or string.lower(device_name):find("digital media", 1, true) ~= nil
  if is_digital_media then
    local configured_group = false
    for _, source in ipairs(room.sources[kind] or {}) do
      if source.device_id == device_id and (source.selection_mode == "favourite_group" or
          source.classification == "favourite_group" or is_configured_favourite_provider(source.name)) then
        configured_group = true break
      end
    end
    if not configured_group then
      log("live selection routing evidence retained without source promotion: room=" .. room.name ..
        " kind=" .. kind .. " proxy=" .. tostring(device_id) .. " class=infrastructure name=" .. device_name)
      return true
    end
  end
  local key = learned_key(room.id, kind, device_id)
  local persisted = learned_sources[key]
  local label = persisted and persisted.label or device_name
  local valid, added = add_source(room, kind, device_id, "live_learned", label)
  if not valid then return false end
  mark_source_assignment(room, kind, device_id, "live_session_assignment")
  if not persisted or persisted.label ~= label then
    learned_sources[key] = {room_id = room.id, kind = kind, device_id = device_id, label = label}
    persist_learned_sources()
  end
  if added then update_source_resolution_status() end
  return true
end

local function current_device_ids(room)
  return tonumber(room_get_variable(room, 1000)) or 0,
    tonumber(room_get_variable(room, 1001)) or 0,
    tonumber(room_get_variable(room, 1002)) or 0
end

local function refresh_current_sources(room)
  local selected_id, audio_id, video_id = current_device_ids(room)
  if video_id > 0 then learn_active_source(room, "watch", video_id) end
  if audio_id > 0 then learn_active_source(room, "listen", audio_id) end
  return selected_id, audio_id, video_id
end

local function source_for_device(room, device_id)
  device_id = tonumber(device_id)
  for _, kind in ipairs({"watch", "listen"}) do
    for _, item in ipairs(room.sources[kind]) do
      if item.device_id == device_id or tonumber(item.digital_media_device) == device_id then return item.name, kind end
    end
  end
  return safe_device_name(device_id), nil
end

local function source_item_for_device(room, device_id)
  device_id = tonumber(device_id)
  for _, kind in ipairs({"watch", "listen"}) do
    for _, item in ipairs(room.sources[kind] or {}) do
      if item.device_id == device_id then return item, kind end
    end
  end
  return nil, nil
end

function DPSBridgeRuntime.remote_command_adapter(source_item, remote_kind)
  source_item = source_item or {}
  local role = string.lower(table.concat({
    tostring(source_item.driver or ""), tostring(source_item.proxy_type or "")
  }, " "))
  if has_context(role, {"satellite.c4i", "cable.c4i", "satellite", "cable proxy"}) then
    return "satellite_proxy", "C4:SendToDevice"
  end
  if has_context(role, {"media_player.c4i", "media_player", "media player", "mediaplayer"}) then
    if remote_kind == "play" or remote_kind == "pause" or remote_kind == "stop" or
        remote_kind == "next" or remote_kind == "previous" then
      return "generic_media_player", "C4:SendToDevice"
    end
    return nil, "unsupported_command_target"
  end
  return nil, "unsupported_command_target"
end

local function supported_remote_commands_for(source_kind, source_item)
  local supported = {}
  for name, command in pairs(REMOTE_COMMANDS) do
    local adapter = DPSBridgeRuntime.remote_command_adapter(source_item, name)
    if adapter and (source_kind == "watch" or not WATCH_ONLY_REMOTE_COMMANDS[name]) then supported[name] = command end
  end
  return supported
end

local function media_metadata(room)
  local raw = room_get_named_variable(room, "CURRENT_MEDIA_INFO", 1031)
    or room_get_named_variable(room, "MEDIA_INFO", 1031)
    or room_get_named_variable(room, "CURRENT_MEDIA", 1005) or ""
  local parsed = type(raw) == "table" and raw or nil
  if not parsed and type(raw) == "string" and raw:match("^%s*{") then
    local ok, decoded = pcall(function() return C4:JsonDecode(raw) end)
    if ok and type(decoded) == "table" then parsed = decoded end
  end
  local function field(...)
    if not parsed then return nil end
    for index = 1, select("#", ...) do
      local value = parsed[select(index, ...)]
      if value ~= nil and tostring(value) ~= "" then return value end
    end
    return nil
  end
  local artwork = field("artwork_url", "image_url", "image", "cover")
  if artwork and not tostring(artwork):match("^https?://") then artwork = nil end
  return raw, field("title", "Title", "station", "Station"), field("artist", "Artist", "station", "Station"),
    field("album", "Album", "location", "Location"), artwork
end

local function current_favourite(room, raw_media)
  local text = type(raw_media) == "table" and json_encode(raw_media) or tostring(raw_media or "")
  for _, item in ipairs(room.favourites) do
    if text:find(item.id, 1, true) or text:find(item.name, 1, true) then return item.name end
  end
  return nil
end

function DPSBridgeRuntime.media_evidence_text(raw_media)
  return string.lower(type(raw_media) == "table" and json_encode(raw_media) or tostring(raw_media or ""))
end

function DPSBridgeRuntime.favourite_confirmation_signal(pending, raw_media)
  local evidence = DPSBridgeRuntime.media_evidence_text(raw_media)
  if evidence == "" or evidence == tostring(pending.pre_request_media_evidence or "") then return nil end
  local favourite_id = string.lower(trim(pending.favourite_id))
  local favourite_name = string.lower(trim(pending.favourite_name))
  local provider_proxy = tonumber(pending.service_proxy_id)
  local provider_identity = provider_proxy and (
    evidence:find("<medsrcdev>" .. tostring(provider_proxy) .. "</medsrcdev>", 1, true) or
    evidence:find('"medsrcdev":' .. tostring(provider_proxy), 1, true))
  if provider_identity and favourite_id ~= "" and evidence:find(favourite_id, 1, true) then
    return "media_provider_and_favourite_id"
  end
  if favourite_id ~= "" and evidence:find(favourite_id, 1, true) then return "media_favourite_id" end
  if favourite_name ~= "" and evidence:find(favourite_name, 1, true) then return "media_favourite_name" end
  return nil
end

function DPSBridgeRuntime.feedback_is_media_identity(room)
  local variable_id = tonumber(room and room.last_feedback_variable)
  if variable_id == 1031 then return true end
  for name, configured_id in pairs((room and room.variable_ids) or {}) do
    if tonumber(configured_id) == variable_id and (name:find("MEDIA", 1, true) or name:find("TITLE", 1, true)) then
      return true
    end
  end
  return false
end

function DPSBridgeRuntime.finish_pending_favourite(room, request_id, result, signal, timed_out)
  local pending = room and room.pending_favourite or nil
  if not pending or pending.request_id ~= request_id then return false end
  if pending.timer then pending.timer:Cancel() pending.timer = nil end
  local now_ms = DPSBridgeRuntime.command_time_ms()
  local latency = math.max(0, now_ms - pending.dispatch_timestamp_ms)
  log("FAVOURITE CONFIRMATION favourite_request_id=" .. pending.request_id ..
    " dispatch_timestamp=" .. pending.dispatch_timestamp ..
    " confirmation_deadline=" .. pending.confirmation_deadline ..
    " confirmation_signal=" .. tostring(signal or "none") ..
    " confirmation_latency_ms=" .. tostring(latency) ..
    " confirmation_result=" .. tostring(result) ..
    " timeout=" .. tostring(timed_out == true))
  if result == "confirmed" then
    DPSBridgeRuntime.log_standard("Favourite confirmed room=" .. room.name .. " station=" .. pending.favourite_name .. " latency=" .. tostring(latency) .. "ms")
    last_favourite_dispatch = "Confirmed " .. room.name .. " / " .. pending.provider .. " / " .. pending.favourite_id
  elseif result == "timed_out" then
    DPSBridgeRuntime.log_standard("Favourite failed room=" .. room.name .. " station=" .. pending.favourite_name .. " reason=confirmation_timeout")
    last_favourite_dispatch = "Timed out/unconfirmed " .. room.name .. " / " .. pending.provider .. " / " .. pending.favourite_id
  else
    last_favourite_dispatch = tostring(result) .. " " .. room.name .. " / " .. pending.provider .. " / " .. pending.favourite_id
  end
  update_property("Last Favourite Dispatch", last_favourite_dispatch)
  room.pending_favourite = nil
  return true
end

local function room_state(room)
  local selected_id = refresh_current_sources(room)
  local selected_name, selected_kind = source_for_device(room, selected_id)
  local selected_item = source_item_for_device(room, selected_id)
  room.active_source_id, room.active_source_kind, room.active_source_name = selected_id, selected_kind, selected_name
  local raw_media, media_title, media_artist, media_album, artwork_url = media_metadata(room)
  local selected_favourite = current_favourite(room, raw_media)
  if room.pending_favourite and DPSBridgeRuntime.command_time_ms() > room.pending_favourite.expiry_timestamp_ms then
    DPSBridgeRuntime.finish_pending_favourite(room, room.pending_favourite.request_id, "timed_out", "deadline_expired", true)
  end
  if room.pending_favourite and not room.pending_favourite.route_logged then
    local _, audio_id = current_device_ids(room)
    if selected_kind == "listen" or (audio_id > 0 and audio_id ~= room.pending_favourite.start_audio_id) then
      room.pending_favourite.route_logged = true
      log("favourite stage=route_changed room=" .. room.name .. " selected_source=" .. tostring(selected_name) ..
        " selected_proxy=" .. tostring(selected_id) .. " audio_proxy=" .. tostring(audio_id) ..
        " expected_service_proxy=" .. tostring(room.pending_favourite.service_proxy_id or "unknown"))
      last_favourite_dispatch = "Route changed; awaiting playback: " .. room.name .. " / " ..
        room.pending_favourite.provider .. " / " .. room.pending_favourite.favourite_id
      update_property("Last Favourite Dispatch", last_favourite_dispatch)
    end
  end
  if room.pending_favourite and selected_favourite then
    local confirmation_signal = DPSBridgeRuntime.favourite_confirmation_signal(room.pending_favourite, raw_media)
    if confirmation_signal and DPSBridgeRuntime.feedback_is_media_identity(room) and
        selected_favourite == room.pending_favourite.favourite_name then
      log("favourite stage=room_feedback_confirmed room=" .. room.name .. " provider=" ..
        room.pending_favourite.provider .. " id=" .. room.pending_favourite.favourite_id .. " name=" .. selected_favourite ..
        " room_state_after=" .. tostring(selected_kind) .. " selected_proxy=" .. tostring(selected_id) ..
        " playback_confirmation=true confirmation_signal=" .. confirmation_signal)
      DPSBridgeRuntime.finish_pending_favourite(room, room.pending_favourite.request_id,
        "confirmed", confirmation_signal, false)
    end
  end
  return {
    id = tostring(room.id), slug = room.slug, name = room.name,
    power = truthy(room_get_variable(room, 1010)),
    selected_device_id = selected_id, selected_device = safe_device_name(selected_id) or "",
    selected_source = selected_name or "", selected_source_kind = selected_kind,
    selected_watch_source = selected_kind == "watch" and selected_name or nil,
    selected_listen_source = selected_kind == "listen" and selected_name or nil,
    selected_favourite = selected_favourite,
    current_media = raw_media, media_title = media_title, media_artist = media_artist,
    media_album = media_album, artwork_url = artwork_url,
    media_wall_info = room_get_named_variable(room, "MEDIA_WALL_INFO", nil),
    volume = tonumber(room_get_variable(room, 1011)), mute = truthy(room_get_variable(room, 1018)),
    sources = room.sources, favourites = room.favourites,
    supported_remote_commands = supported_remote_commands_for(selected_kind, selected_item), bridge_version = VERSION
  }
end

local function send_sse_room(room)
  local payload = "data: " .. json_encode({type = "room_state", room = room_state(room)}) .. "\n\n"
  for handle, _ in pairs(sse_clients) do C4:ServerSend(handle, payload) end
end

local function send_sse_snapshot()
  local payload = ""
  for _, room in ipairs(exposed_rooms) do
    payload = payload .. "data: " .. json_encode({type = "room_state", room = room_state(room)}) .. "\n\n"
  end
  return payload
end

function DPSBridgeRuntime.physical_source_payload()
  local result = {}
  for _, source in pairs(physical_sources) do result[#result + 1] = source end
  table.sort(result, function(a, b)
    if a.source_kind ~= b.source_kind then return a.source_kind < b.source_kind end
    return string.lower(tostring(a.control4_name)) < string.lower(tostring(b.control4_name))
  end)
  return result
end

function DPSBridgeRuntime.system_room_payload()
  local result = {}
  for _, room in ipairs(discovered_rooms) do
    local sources = {watch = {}, listen = {}}
    for _, kind in ipairs({"watch", "listen"}) do
      for _, source in ipairs((room.sources or {})[kind] or {}) do
        local item = {}
        for key, value in pairs(source) do
          if key ~= "route" and key ~= "binding_signals" then item[key] = value end
        end
        sources[kind][#sources[kind] + 1] = item
      end
    end
    result[#result + 1] = {
      id = tostring(room.id), slug = room.slug, name = room.name,
      ha_exposed = exposed_by_id[room.id] ~= nil,
      sources = sources,
      favourites = room.favourites or {}
    }
  end
  return result
end

local function online_media_service_payload()
  local result = {}
  for _, service in pairs(online_media_services) do
    local item, proxies, rooms = {}, {}, {}
    for key, value in pairs(service) do
      if key ~= "proxy_ids" and key ~= "room_ids" then item[key] = value end
    end
    for proxy_id, metadata in pairs(service.proxy_ids or {}) do
      proxies[#proxies + 1] = {
        id = tonumber(proxy_id), name = metadata.name, driver = metadata.driver,
        proxy_type = metadata.proxy_type
      }
    end
    for room_id, room_name in pairs(service.room_ids or {}) do
      rooms[#rooms + 1] = {id = tostring(room_id), name = room_name}
    end
    table.sort(proxies, function(a, b) return tonumber(a.id) < tonumber(b.id) end)
    table.sort(rooms, function(a, b) return string.lower(a.name) < string.lower(b.name) end)
    item.proxies, item.available_rooms = proxies, rooms
    result[#result + 1] = item
  end
  table.sort(result, function(a, b) return string.lower(a.name) < string.lower(b.name) end)
  return result
end

local function rebuild_online_media_services()
  online_media_services = {}
  local function ensure_service(key, name)
    local service = online_media_services[key]
    if not service then
      service = {
        provider_id = key, name = name, service_type = "online_media_service",
        scope = "project", proxy_ids = {}, room_ids = {}, favourites = {},
        underlying_playback_infrastructure = 100002,
        direct_control_supported = "unknown",
        composer_fallback_required = "unknown",
        selection_mechanism = "provider-specific Media Service Proxy semantics"
      }
      if key == "tunein" then
        service.provider_adapter = "composer_broadcast_audio"
        service.direct_control_supported = "no"
        service.composer_fallback_required = "all favourites"
        service.selection_mechanism = "Composer Favourite Requested to fixed room Broadcast Audio action"
      elseif key == "amazon-music" then
        service.provider_adapter = "amazon_music_unresolved"
      else service.provider_adapter = "generic_unresolved" end
      online_media_services[key] = service
    end
    return service
  end
  for device_id, metadata in pairs(topology_devices) do
    local key, name = media_service_identity(metadata)
    if key then
      local service = ensure_service(key, name)
      service.proxy_ids[tostring(device_id)] = {
        name = metadata.name, driver = metadata.driver, proxy_type = metadata.proxy_type
      }
    end
  end
  for _, room in ipairs(discovered_rooms) do
    for _, source in ipairs(room.sources.listen or {}) do
      local key, name = media_service_identity(source)
      if key then
        local service = ensure_service(key, name)
        service.room_ids[tostring(room.id)] = room.name
        service.proxy_ids[tostring(source.device_id)] = {
          name = source.control4_name or source.name, driver = source.driver, proxy_type = source.proxy_type
        }
      end
    end
  end
  for _, favourite in ipairs(global_favourites) do
    local wanted = slugify(favourite.provider)
    for key, service in pairs(online_media_services) do
      if key == wanted or slugify(service.name) == wanted then
        service.favourites[#service.favourites + 1] = favourite
      end
    end
  end
  online_media_service_count = count_entries(online_media_services)
  local names = {}
  for _, service in ipairs(online_media_service_payload()) do names[#names + 1] = service.name end
  update_property("Online Media Services Discovered", online_media_service_count)
  update_property("Online Media Services", #names > 0 and table.concat(names, ", ") or "None")
  log("ONLINE MEDIA SERVICES DISCOVERED = " .. tostring(online_media_service_count))
end

local function topology_candidate_payload()
  local by_id, result = {}, {}
  for _, room in ipairs(discovered_rooms) do
    for _, kind in ipairs({"watch", "listen"}) do
      for _, candidate in ipairs((topology_sources[room.id] or {watch = {}, listen = {}})[kind]) do
        local key = tostring(candidate.device_id)
        local item = by_id[key]
        if not item then
          item = {
            proxy_id = candidate.device_id, name = candidate.name, driver = candidate.driver,
            model = candidate.model, proxy_type = candidate.proxy_type,
            classification = candidate.classification, classification_reason = candidate.classification_reason,
            source_eligible = candidate.source_eligible, confidence = candidate.confidence,
            kinds = {}, assignments = {}
          }
          by_id[key], result[#result + 1] = item, item
        end
        item.kinds[kind] = true
        item.assignments[#item.assignments + 1] = {
          room_id = tostring(room.id), room_name = room.name, source_kind = kind,
          routable = true, route_hops = candidate.route_hops, route = candidate.route
        }
      end
    end
  end
  for _, item in ipairs(result) do
    local kinds = {}
    for kind, _ in pairs(item.kinds) do kinds[#kinds + 1] = kind end
    table.sort(kinds)
    item.kinds = kinds
  end
  table.sort(result, function(a, b) return string.lower(a.name) < string.lower(b.name) end)
  return result
end

local function response(handle, status, body, content_type, keep_open)
  body = body or ""
  local headers = "HTTP/1.1 " .. status .. "\r\nContent-Type: " .. (content_type or "application/json") ..
    "\r\nCache-Control: no-store\r\nX-Content-Type-Options: nosniff\r\n"
  if keep_open then headers = headers .. "Connection: keep-alive\r\n\r\n"
  else headers = headers .. "Content-Length: " .. tostring(#body) .. "\r\nConnection: close\r\n\r\n" end
  C4:ServerSend(handle, headers .. body)
  last_request_result = status
  log("API response status: " .. status .. " path=" .. last_request_path)
  if not keep_open then C4:ServerCloseClient(handle) end
end

local function fail(handle, status, code)
  response(handle, status, json_encode({error = code}))
end

function DPSBridgeRuntime.authorized(headers)
  local expected = DPSBridgeRuntime.active_api_token or property_value("API Token", "")
  return expected ~= "" and headers["authorization"] == "Bearer " .. expected
end

function DPSBridgeRuntime.find_source(room, kind, body)
  for _, item in ipairs(room.sources[kind] or {}) do
    if item.name == body.source or item.device_id == tonumber(body.device_id) then return item end
  end
  return nil
end

function DPSBridgeRuntime.source_requires_favourite(room, item)
  if item.classification == "favourite_group" or item.selection_mode == "favourite_group" then return true end
  local proxy_name = safe_device_name(item.device_id) or ""
  for _, favourite in ipairs(room.favourites) do
    local provider = string.lower(trim(favourite.provider))
    local source_name = string.lower(trim(item.name))
    if provider == source_name then
      if item.classification == "media_service" then return true end
      return string.lower(proxy_name) ~= source_name
    end
  end
  return false
end

local function mark_favourite_groups(room)
  local providers = {}
  for _, favourite in ipairs(room.favourites) do providers[string.lower(trim(favourite.provider))] = favourite.provider end
  local preferred = {}
  for _, item in ipairs(room.sources.listen) do
    local name = string.lower(trim(item.name))
    for provider_key, _ in pairs(providers) do
      if item.classification == "media_service" and name:find(provider_key, 1, true) then preferred[provider_key] = item end
    end
  end
  local result, emitted = {}, {}
  for _, item in ipairs(room.sources.listen) do
    local provider_key = string.lower(trim(item.name))
    if not providers[provider_key] then
      for candidate, _ in pairs(providers) do
        if provider_key:find(candidate, 1, true) then provider_key = candidate break end
      end
    end
    local favourite_provider = providers[provider_key]
    if favourite_provider and (item == preferred[provider_key] or not preferred[provider_key]) and not emitted[provider_key] then
      item.selection_mode = "favourite_group"
      item.classification = "favourite_group"
      item.source_eligible = true
      item.name, item.friendly_name = favourite_provider, favourite_provider
      item.classification_reason = "configured " .. favourite_provider .. " My Favourites group"
      item.default_visible = true
      item.service_proxy_id = preferred[provider_key] and preferred[provider_key].device_id or nil
      if item.device_id == 100002 then item.digital_media_device = 100002 end
      item.physical_source_id = tostring(item.service_proxy_id or ("service:" .. provider_key))
      result[#result + 1], emitted[provider_key] = item, true
    elseif favourite_provider and preferred[provider_key] then
      preferred[provider_key].digital_media_device = item.device_id == 100002 and 100002 or preferred[provider_key].digital_media_device
      preferred[provider_key].provenance = preferred[provider_key].provenance or {}
      for origin, value in pairs(item.provenance or {}) do preferred[provider_key].provenance[origin] = value end
      log("favourite group deduplicated: room=" .. room.name .. " provider=" .. favourite_provider ..
        " service_proxy=" .. tostring(preferred[provider_key].device_id) ..
        " infrastructure_proxy=" .. tostring(item.device_id))
    else
      result[#result + 1] = item
    end
  end
  room.sources.listen = result
end

local function record_command(room, command, target)
  local timestamp = os.date("%Y-%m-%d %H:%M:%S")
  room.last_command = timestamp .. " " .. command .. (target and (" target=" .. tostring(target)) or "")
  last_global_command, last_global_command_at = command, timestamp
  last_global_command_target = target and tostring(target) or tostring(room.id)
  record_activity("commands")
  update_health_properties(true)
  log("command sent to Control4 room: room=" .. room.name .. " " .. room.last_command)
end

-- local function validate_source_selection (namespaced to protect Lua's 200-local ceiling)
function DPSBridgeRuntime.validate_source_selection(room, kind, item)
  if not room or not discovered_by_id[tonumber(room.id)] then return false, "room_not_discovered" end
  if not item or tonumber(item.room_id) ~= tonumber(room.id) then return false, "source_not_assigned_to_room" end
  if item.source_kind ~= kind then return false, "source_kind_mismatch" end
  if not item.source_eligible then return false, "source_not_user_selectable" end
  if item.classification == "infrastructure" or item.classification == "endpoint" or
      item.classification == "receiver_service" or item.classification == "unknown" then
    return false, "unsafe_source_classification"
  end
  if item.classification == "favourite_group" or item.selection_mode == "favourite_group" then
    return false, "favourite_required"
  end
  if not tonumber(item.device_id) or tonumber(item.device_id) <= 0 or not safe_device_name(item.device_id) then
    return false, "invalid_source_proxy"
  end
  local provenance = item.provenance or {}
  if item.routable ~= true and not (provenance.live_learned or provenance.manual or provenance.legacy) then
    return false, "source_not_routable_or_trusted"
  end
  return true
end

-- local function favourite_route_context (namespaced)
function DPSBridgeRuntime.favourite_route_context(room, favourite)
  local selected_id, audio_id, video_id = current_device_ids(room)
  local selected_name, selected_kind = source_for_device(room, selected_id)
  local provider_key = string.lower(trim(favourite.provider))
  local service_proxy, digital_media = nil, nil
  for _, source in ipairs(room.sources.listen) do
    if string.lower(trim(source.name)):find(provider_key, 1, true) then
      service_proxy = source.service_proxy_id or
        (source.classification == "media_service" and source.device_id) or service_proxy
      digital_media = source.digital_media_device or
        (source.device_id == 100002 and 100002) or digital_media
    end
    if source.device_id == 100002 or string.lower(tostring(source.control4_name or "")):find("digital media", 1, true) then
      digital_media = source.device_id
    end
  end
  return {
    selected_id = selected_id, audio_id = audio_id, video_id = video_id,
    selected_name = selected_name or "", selected_kind = selected_kind or
      (truthy(room_get_variable(room, 1010)) and "unknown" or "off"),
    service_proxy_id = service_proxy, digital_media_device = digital_media
  }
end

function DPSBridgeRuntime.favourite_routed_to_room(favourite, room)
  if not favourite or not room or favourite.availability ~= "available" then return false end
  for _, room_id in ipairs(favourite.rooms or {}) do
    if tonumber(room_id) == tonumber(room.id) then return true end
  end
  return false
end

function DPSBridgeRuntime.dispatch_composer_favourite(room, favourite)
  C4:SetVariable("Last Favourite ID", favourite.id)
  C4:SetVariable("Last Favourite Name", favourite.name)
  C4:SetVariable("Last Favourite Room ID", tostring(room.id))
  C4:SetVariable("Last Favourite Room Name", room.name)
  C4:SetVariable("Last Favourite Provider", favourite.provider)
  C4:SetVariable("Target Room ID", tostring(room.id))
  C4:SetVariable("Target Room Name", room.name)
  C4:SetVariable("Provider", favourite.provider)
  C4:SetVariable("Favourite ID", favourite.id)
  C4:SetVariable("Favourite Name", favourite.name)
  C4:FireEventByID(1)
end

-- local function resolve_remote_target (namespaced)
function DPSBridgeRuntime.resolve_remote_target(room, remote_kind)
  local selected_id, audio_id, video_id = current_device_ids(room)
  local active_id = tonumber(room.active_source_id) or 0
  local active_name, active_kind = source_for_device(room, active_id)
  if not active_kind then active_id, active_name, active_kind = selected_id, source_for_device(room, selected_id) end
  if active_kind == "watch" then
    local video_name, video_kind = source_for_device(room, video_id)
    if video_kind == "watch" then active_id, active_name = video_id, video_name end
  elseif active_kind == "listen" then
    local audio_name, audio_kind = source_for_device(room, audio_id)
    if audio_kind == "listen" then active_id, active_name = audio_id, audio_name end
  else
    local selected_name, selected_kind = source_for_device(room, selected_id)
    active_id, active_name, active_kind = selected_id, selected_name, selected_kind
  end
  if active_id <= 0 or not active_kind then return nil, "no_selected_source" end
  local active_item = source_item_for_device(room, active_id)
  if not active_item or not active_item.source_eligible or active_item.classification == "infrastructure" or
      active_item.classification == "endpoint" or active_item.classification == "receiver_service" or
      active_item.classification == "unknown" or active_item.classification == "favourite_group" then
    return nil, "unsafe_remote_target"
  end
  if WATCH_ONLY_REMOTE_COMMANDS[remote_kind] and active_kind ~= "watch" then
    return nil, "command_not_supported_for_active_source"
  end
  return {
    id = active_id, name = active_name or safe_device_name(active_id) or "Unknown", kind = active_kind,
    driver = active_item.driver, proxy_type = active_item.proxy_type, classification = active_item.classification
  }
end

function DPSBridgeRuntime.command_time_ms()
  local ok, value = pcall(function() return C4:GetTime() end)
  if ok and tonumber(value) then return tonumber(value) end
  return math.floor((os.clock and os.clock() or os.time()) * 1000)
end

-- local function apply_command (namespaced)
function DPSBridgeRuntime.apply_command(room, kind, body)
  if activity_count("commands") >= 10 then
    log("STABILITY GUARD: command rate limit reached; command rejected room=" .. tostring(room and room.name or "unknown") ..
      " kind=" .. tostring(kind))
    return false, "command_rate_limited"
  end
  if kind == "watch" or kind == "listen" then
    local item = DPSBridgeRuntime.find_source(room, kind, body)
    if not item then return false, "unknown_source" end
    if kind == "listen" and DPSBridgeRuntime.source_requires_favourite(room, item) then
      log("listen service requires favourite selection: room=" .. room.name .. " source=" .. item.name ..
        " proxy=" .. tostring(item.device_id))
      return false, "favourite_required"
    end
    local safe, safety_error = DPSBridgeRuntime.validate_source_selection(room, kind, item)
    if not safe then
      DPSBridgeRuntime.log_standard("source command rejected room=" .. room.name .. " kind=" .. kind .. " source=" .. item.name .. " reason=" .. tostring(safety_error))
      log("source selection rejected: room=" .. room.name .. " kind=" .. kind .. " proxy=" ..
        tostring(item.device_id) .. " reason=" .. tostring(safety_error))
      return false, safety_error
    end
    local command = kind == "watch" and "SELECT_VIDEO_DEVICE" or "SELECT_AUDIO_DEVICE"
    local selection_key = tostring(room.id) .. "|" .. kind .. "|" .. tostring(item.device_id)
    local now = current_seconds()
    if last_selection_keys[selection_key] and now - last_selection_keys[selection_key] < 2 then
      log("source selection suppressed: duplicate within 2 seconds key=" .. selection_key)
      return false, "duplicate_source_selection_suppressed"
    end
    local dispatched, dispatch_error = pcall(function()
      C4:SendToDevice(room.id, command, {deviceid = item.device_id})
    end)
    if not dispatched then
      log_error("source selection dispatch failed: room=" .. room.name .. " proxy=" .. tostring(item.device_id) ..
        " error=" .. tostring(dispatch_error))
      return false, "source_selection_dispatch_failed"
    end
    last_selection_keys[selection_key] = now
    last_source_selection = os.date("%Y-%m-%d %H:%M:%S") .. " room=" .. room.name .. " kind=" .. kind ..
      " proxy=" .. tostring(item.device_id) .. " command_target_room=" .. tostring(room.id)
    record_command(room, command, item.device_id)
    DPSBridgeRuntime.log_standard("source command accepted room=" .. room.name .. " kind=" .. kind .. " source=" .. item.name)
    return true
  elseif kind == "volume" then
    local level = tonumber(body.level)
    if not level or level < 0 or level > 100 then return false, "invalid_volume" end
    level = math.floor(level + 0.5)
    local dispatched = pcall(function() C4:SendToDevice(room.id, "SET_VOLUME_LEVEL", {LEVEL = level}) end)
    if not dispatched then return false, "volume_dispatch_failed" end
    record_command(room, "SET_VOLUME_LEVEL", level)
    return true
  elseif kind == "mute" then
    if type(body.mute) ~= "boolean" then return false, "invalid_mute" end
    local command = body.mute and "MUTE_ON" or "MUTE_OFF"
    local dispatched = pcall(function() C4:SendToDevice(room.id, command, {}) end)
    if not dispatched then return false, "mute_dispatch_failed" end
    record_command(room, command)
    return true
  elseif kind == "off" then
    local dispatched = pcall(function() C4:SendToDevice(room.id, "ROOM_OFF", {}) end)
    if not dispatched then return false, "room_off_dispatch_failed" end
    record_command(room, "ROOM_OFF")
    return true
  elseif kind == "favourite" then
    local found = nil
    for _, item in ipairs(room.favourites) do
      if item.id == tostring(body.favourite_id or "") or item.name == tostring(body.name or "") then found = item break end
    end
    if not found then return false, "unknown_favourite" end
    local route_context = DPSBridgeRuntime.favourite_route_context(room, found)
    local pre_request_media = media_metadata(room)
    if room.pending_favourite then
      DPSBridgeRuntime.finish_pending_favourite(room, room.pending_favourite.request_id,
        "superseded", "new_favourite_request", false)
    end
    favourite_request_sequence = favourite_request_sequence + 1
    local dispatch_timestamp_ms = DPSBridgeRuntime.command_time_ms()
    local request_id = tostring(room.id) .. "-" .. tostring(dispatch_timestamp_ms) .. "-" ..
      tostring(favourite_request_sequence)
    local dispatch_timestamp = os.date("%Y-%m-%d %H:%M:%S")
    local confirmation_deadline = dispatch_timestamp .. " + " ..
      tostring(FAVOURITE_CONFIRMATION_WINDOW_MS) .. "ms"
    local dispatch_method = "composer_fallback"
    DPSBridgeRuntime.log_standard("FAVOURITE REQUEST room=" .. room.name .. " favourite=" .. found.name)
    log("FAVOURITE REQUEST room=" .. room.name .. " favourite=" .. found.name .. " group=" .. found.provider ..
      " current_room_state=" .. route_context.selected_kind ..
      " current_watch_source=" .. tostring(route_context.video_id) ..
      " current_selected_proxy=" .. tostring(route_context.selected_id) ..
      " digital_media_device=" .. tostring(route_context.digital_media_device or "unknown") ..
      " tunein_proxy=" .. tostring(route_context.service_proxy_id or "unknown") ..
      " dispatch_method=" .. dispatch_method)
    log("favourite stage=request_validated room=" .. room.name .. " provider=" .. found.provider ..
      " id=" .. found.id .. " name=" .. found.name)
    local dispatch_ok, dispatch_error = pcall(function()
      log("favourite stage=composer_fallback room=" .. room.name .. " provider=" .. found.provider .. " id=" .. found.id)
      log("favourite stage=composer_variables room=" .. room.name .. " provider=" .. found.provider .. " id=" .. found.id)
      log("favourite stage=event_dispatch_attempt event=Favourite Requested event_id=1 method=FireEventByID room=" ..
        room.name .. " provider=" .. found.provider .. " id=" .. found.id)
      DPSBridgeRuntime.dispatch_composer_favourite(room, found)
      DPSBridgeRuntime.log_standard("Favourite Requested dispatched room=" .. room.name .. " favourite=" .. found.name)
      log("favourite stage=event_dispatched event=Favourite Requested event_id=1 method=FireEventByID room=" ..
        room.name .. " provider=" .. found.provider .. " id=" .. found.id)
    end)
    if not dispatch_ok then
      last_favourite_dispatch = "Failed " .. room.name .. " / " .. found.provider .. " / " .. found.id .. ": " .. tostring(dispatch_error)
      update_property("Last Favourite Dispatch", last_favourite_dispatch)
      log_error("Favourite Requested dispatch failed: " .. tostring(dispatch_error))
      return false, "favourite_dispatch_failed"
    end
    room.pending_favourite = {
      request_id = request_id, room_id = room.id, provider = found.provider,
      favourite_id = found.id, favourite_name = found.name,
      dispatch_timestamp = dispatch_timestamp, dispatch_timestamp_ms = dispatch_timestamp_ms,
      confirmation_deadline = confirmation_deadline,
      expiry_timestamp_ms = dispatch_timestamp_ms + FAVOURITE_CONFIRMATION_WINDOW_MS,
      pre_request_room_state = route_context.selected_kind,
      pre_request_selected_proxy = route_context.selected_id,
      pre_request_audio_proxy = route_context.audio_id,
      pre_request_media_evidence = DPSBridgeRuntime.media_evidence_text(pre_request_media),
      start_selected_id = route_context.selected_id, start_audio_id = route_context.audio_id,
      start_video_id = route_context.video_id,
      service_proxy_id = route_context.service_proxy_id,
      digital_media_device = route_context.digital_media_device, route_logged = false,
      dispatch_method = dispatch_method
    }
    room.pending_favourite.timer = C4:SetTimer(FAVOURITE_CONFIRMATION_WINDOW_MS, function()
      if room.pending_favourite and room.pending_favourite.request_id == request_id then
        room.pending_favourite.timer = nil
        DPSBridgeRuntime.finish_pending_favourite(room, request_id, "timed_out", "deadline_expired", true)
      end
    end, false)
    last_favourite_dispatch = "Dispatched via " .. dispatch_method .. "; awaiting room feedback: " ..
      room.name .. " / " .. found.provider .. " / " .. found.id
    update_property("Last Favourite Dispatch", last_favourite_dispatch)
    log("favourite stage=dispatch_complete dispatch_method=" .. dispatch_method .. " favourite_request_id=" .. request_id ..
      " dispatch_timestamp=" .. dispatch_timestamp .. " confirmation_deadline=" .. confirmation_deadline ..
      " confirmation_signal=none confirmation_latency_ms=0 confirmation_result=pending timeout=false" ..
      " room=" .. room.name .. " provider=" .. found.provider .. " id=" .. found.id)
    record_command(room, "FAVOURITE_REQUESTED", found.id)
    return true, nil, {accepted = true, dispatched = true, confirmation = "pending_room_feedback",
      playback_confirmed = false, playback_timed_out = false,
      favourite_request_id = request_id, confirmation_deadline = confirmation_deadline,
      room_id = tostring(room.id), provider = found.provider, favourite_id = found.id,
      dispatch_method = dispatch_method}
  elseif REMOTE_COMMANDS[kind] then
    local target, target_error = DPSBridgeRuntime.resolve_remote_target(room, kind)
    if not target then return false, target_error end
    local command = REMOTE_COMMANDS[kind]
    local adapter, dispatch_method = DPSBridgeRuntime.remote_command_adapter(target, kind)
    if not adapter then
      DPSBridgeRuntime.log_standard("source command rejected room=" .. room.name .. " command=" .. kind .. " reason=" .. tostring(dispatch_method or "unsupported_command_target"))
      log("REMOTE COMMAND TRACE source=" .. tostring(target.name) ..
        " source_driver=" .. tostring(target.driver or "unknown") ..
        " physical_source_proxy=" .. tostring(target.id) ..
        " resolved_command_target=" .. tostring(target.id) ..
        " command_adapter=unsupported command=" .. tostring(command) ..
        " dispatch_method=none dispatch_duration_ms=0 dispatch_result=rejected:" ..
        tostring(dispatch_method or "unsupported_command_target"))
      return false, dispatch_method or "unsupported_command_target"
    end
    local dispatch_started = DPSBridgeRuntime.command_time_ms()
    local dispatched, dispatch_error = pcall(function() C4:SendToDevice(target.id, command, {}) end)
    local dispatch_duration = math.max(0, DPSBridgeRuntime.command_time_ms() - dispatch_started)
    log("REMOTE COMMAND TRACE source=" .. tostring(target.name) ..
      " source_driver=" .. tostring(target.driver or "unknown") ..
      " physical_source_proxy=" .. tostring(target.id) ..
      " resolved_command_target=" .. tostring(target.id) ..
      " command_adapter=" .. tostring(adapter) .. " command=" .. tostring(command) ..
      " dispatch_method=" .. tostring(dispatch_method) ..
      " dispatch_duration_ms=" .. tostring(dispatch_duration) ..
      " dispatch_result=" .. (dispatched and "call_returned" or ("failed:" .. tostring(dispatch_error))))
    if not dispatched then return false, "remote_dispatch_failed" end
    record_command(room, command, target.id)
    DPSBridgeRuntime.log_standard("source command accepted room=" .. room.name .. " source=" .. tostring(target.name) .. " command=" .. kind)
    return true
  end
  return false, "unknown_command"
end

-- local function route(handle, method, path, headers, body) -- namespaced
function DPSBridgeRuntime.route(handle, method, path, headers, body)
  last_request_path = method .. " " .. path
  log("request method/path: " .. last_request_path)
  if not DPSBridgeRuntime.authorized(headers) then
    DPSBridgeRuntime.emit_log("authentication failure for " .. last_request_path)
    fail(handle, "401 Unauthorized", "unauthorized")
    return
  end
  log("authentication success for " .. last_request_path)
  if method == "GET" and path == "/api/rooms" then
    local result = {}
    for _, room in ipairs(exposed_rooms) do result[#result + 1] = room_state(room) end
    response(handle, "200 OK", json_encode({rooms = result}))
    return
  elseif method == "GET" and path == "/api/system/rooms" then
    response(handle, "200 OK", json_encode({
      rooms = DPSBridgeRuntime.system_room_payload(),
      control4_rooms_discovered = #discovered_rooms,
      control4_rooms_scanned = rooms_scanned,
      ha_rooms_exposed = #exposed_rooms
    }))
    return
  elseif method == "GET" and path == "/api/sources" then
    response(handle, "200 OK", json_encode({
      physical_sources = DPSBridgeRuntime.physical_source_payload(),
      routing_candidates = topology_candidate_payload(),
      devices_scanned = count_entries(topology_devices),
      graph_nodes = topology_graph_node_count,
      graph_edges = topology_edge_count,
      routes = topology_route_count,
      infrastructure_nodes = infrastructure_node_count,
      ambiguous_candidates = ambiguous_candidate_count,
      unique_physical_logical_sources = unique_physical_total,
      unique_physical_watch_sources = unique_physical_watch,
      unique_physical_listen_sources = unique_physical_listen,
      room_watch_assignments = room_watch_assignments,
      room_listen_assignments = room_listen_assignments
    }))
    return
  elseif method == "GET" and path == "/api/online-media-services" then
    response(handle, "200 OK", json_encode({
      services = online_media_service_payload(),
      services_discovered = online_media_service_count,
      digital_media_infrastructure = 100002
    }))
    return
  elseif method == "GET" and path == "/api/events" then
    sse_clients[handle] = true
    update_health_properties(true)
    log("SSE client connected: handle=" .. tostring(handle))
    response(handle, "200 OK", "retry: 2000\n\n" .. send_sse_snapshot(), "text/event-stream", true)
    return
  elseif method == "POST" and path == "/api/topology/refresh" then
    local ok = reload_room_configuration()
    if ok then response(handle, "202 Accepted", json_encode({accepted = true, status = source_refresh_status}))
    else fail(handle, "503 Service Unavailable", "source_refresh_failed") end
    return
  elseif method == "GET" and path == "/api/favourites" then
    response(handle, "200 OK", json_encode({scope = "global", favourites = global_favourites}))
    return
  end
  local selector, suffix = path:match("^/api/rooms/([^/]+)(.*)$")
  local room = DPSBridgeRuntime.find_room(selector, true)
  if not room then fail(handle, "404 Not Found", "room_not_found") return end
  log("request room resolved: selector=" .. tostring(selector) .. " room=" .. room.name .. " id=" .. tostring(room.id))
  if method == "GET" and suffix == "" then response(handle, "200 OK", json_encode(room_state(room)))
  elseif method == "GET" and suffix == "/sources" then response(handle, "200 OK", json_encode(room.sources))
  elseif method == "GET" and suffix == "/favourites" then response(handle, "200 OK", json_encode({favourites = room.favourites}))
  elseif method == "POST" then
    local command = suffix:match("^/([^/]+)$")
    local ok, err, details = DPSBridgeRuntime.apply_command(room, command, DPSBridgeRuntime.json_decode(body))
    if ok then response(handle, "202 Accepted", json_encode(details or {accepted = true}))
    elseif err == "unsupported_command_target" or err == "command_not_supported_for_active_source" or
        err == "unsafe_remote_target" then
      fail(handle, "409 Conflict", err)
    else fail(handle, "400 Bad Request", err) end
  else fail(handle, "404 Not Found", "not_found") end
end

-- local function try_request -- namespaced
function DPSBridgeRuntime.try_request(handle)
  local client = clients[handle]
  if not client then return end
  local header_end = client.buffer:find("\r\n\r\n", 1, true)
  if not header_end then return end
  local header_text = client.buffer:sub(1, header_end - 1)
  local method, path = header_text:match("^(%u+)%s+([^%s]+)%s+HTTP/%d%.%d")
  if not method then fail(handle, "400 Bad Request", "bad_request") return end
  local headers = {}
  for name, value in header_text:gmatch("\r\n([^:]+):%s*([^\r\n]+)") do headers[string.lower(name)] = trim(value) end
  local length = tonumber(headers["content-length"] or "0") or 0
  if length > MAX_REQUEST_BYTES then fail(handle, "413 Payload Too Large", "payload_too_large") return end
  local body_start = header_end + 4
  if #client.buffer - body_start + 1 < length then return end
  DPSBridgeRuntime.route(handle, method, path:match("^[^?]+"), headers, client.buffer:sub(body_start, body_start + length - 1))
  if not sse_clients[handle] then clients[handle] = nil end
end

local function stop_server(reason, update_status)
  log("listener stop requested" .. (reason and (" by " .. reason) or ""))
  if server_port then
    local old_port = server_port
    local ok, err = pcall(function() C4:DestroyServer(old_port) end)
    if not ok then log_error("listener error: C4:DestroyServer failed: " .. tostring(err)) end
  end
  server_port, clients, sse_clients, listener_state = nil, {}, {}, "stopped"
  if update_status ~= false then set_status("Stopped") end
end

local function update_operational_status()
  if listener_state == "online" and server_port then
    if #exposed_rooms > 0 then
      set_status("Listening on 0.0.0.0:" .. tostring(server_port) .. " - " .. tostring(#exposed_rooms) .. " rooms exposed")
    else set_status("Listening on 0.0.0.0:" .. tostring(server_port) .. " - No rooms exposed") end
  elseif not property_enabled("Bridge Enabled", "On") then set_status("Disabled")
  elseif listener_state == "stopped" then set_status("Stopped")
  else set_status("Waiting for room configuration") end
end

local function start_server(reason)
  log("bridge enable requested" .. (reason and (" by " .. reason) or ""))
  stop_server("restart", false)
  if not property_enabled("Bridge Enabled", "On") then listener_state = "disabled" set_status("Disabled") return false end
  local requested_port = tonumber(Properties["Listening Port"])
  if not requested_port or requested_port < 1024 or requested_port > 65535 then
    log_error("Invalid listening port") set_status("Error: invalid listening port") return false
  end
  server_port = requested_port
  last_startup_attempt = os.date("%Y-%m-%d %H:%M:%S")
  listener_state = "create/bind requested"
  set_status("Starting on 0.0.0.0:" .. tostring(server_port))
  log("listener create attempt: C4:CreateServer(" .. tostring(server_port) .. ")")
  log("listener bind attempt: all controller LAN interfaces, port " .. tostring(server_port))
  local ok, err = pcall(function() C4:CreateServer(server_port) end)
  if not ok then
    listener_state = "create failed" log_error("listener error: " .. tostring(err))
    set_status("Error: " .. tostring(err)) server_port = nil return false
  end
  log("listener create call accepted; awaiting OnServerStatusChanged")
  return true
end

local function raw_room_identity(key, value)
  local room_id = tonumber(key)
  local returned_name = nil
  if type(value) == "number" or (type(value) == "string" and tonumber(value)) then room_id = tonumber(value)
  elseif type(value) == "table" then
    room_id = tonumber(value.deviceId or value.deviceID or value.id) or room_id
    returned_name = value.deviceName or value.name
  elseif type(value) == "string" then returned_name = value end
  return room_id, returned_name
end

local function persisted_value(name)
  local ok, value = pcall(function() return C4:PersistGetValue(name) end)
  return ok and value or nil
end

local function persist_exposed_rooms()
  local room_ids = {}
  for room_id, enabled in pairs(explicit_exposed_ids) do
    if enabled then room_ids[#room_ids + 1] = tonumber(room_id) end
  end
  table.sort(room_ids)
  local payload = {schema_version = 1, room_ids = room_ids}
  local ok, err = pcall(function()
    C4:PersistSetValue("ExplicitExposedRoomsV1", payload, false)
  end)
  if not ok then
    log_error("Unable to persist explicit exposed rooms: " .. tostring(err))
    return false
  end
  log("explicit exposed-room set persisted: key=ExplicitExposedRoomsV1 room_ids=[" ..
    table.concat(room_ids, ",") .. "]")
  return true
end

local function load_exposed_rooms()
  explicit_exposed_ids = {}
  local raw = persisted_value("ExplicitExposedRoomsV1")
  if raw == nil or trim(raw) == "" then
    log("explicit exposed-room configuration is empty; no room will be exposed until explicitly added")
    return
  end
  local decoded = raw
  if type(raw) == "string" then
    local ok, value = pcall(function() return C4:JsonDecode(raw) end)
    if not ok or type(value) ~= "table" then
      log_error("Unable to decode explicit exposed-room configuration; preserving no exposure")
      return
    end
    decoded = value
  end
  local values = decoded.room_ids or decoded
  if type(values) ~= "table" then return end
  for _, value in pairs(values) do
    local room_id = tonumber(value)
    if room_id and discovered_by_id[room_id] then explicit_exposed_ids[room_id] = true end
  end
end

local function update_dynamic_room_lists(list_string)
  exposure_room_by_display, assignment_room_by_display = {}, {}
  for _, room in ipairs(discovered_rooms) do
    exposure_room_by_display[room.display] = room
    assignment_room_by_display[room.display] = room
  end
  for _, property_name in ipairs({"Bridged Room", "Exposure Room", "Assignment Room"}) do
    local ok, err = pcall(function() C4:UpdatePropertyList(property_name, list_string) end)
    if not ok then error("Room list population failed for " .. property_name .. ": " .. tostring(err)) end
  end
end

local function enumerate_rooms()
  log("room enumeration attempt using C4:GetDevicesByC4iName(roomdevice.c4i)")
  local ok, raw_rooms = pcall(function() return C4:GetDevicesByC4iName("roomdevice.c4i") end)
  if not ok or type(raw_rooms) ~= "table" then
    log_error("Room discovery failed: " .. tostring(raw_rooms)) update_property("Room Discovery Status", "Discovery failed") return false
  end
  discovered_rooms, discovered_by_id, discovered_by_display = {}, {}, {}
  local name_counts = {}
  for key, value in pairs(raw_rooms) do
    log("ROOM RAW ENTRY = key=" .. tostring(key) .. " value=" .. safe_raw_value(value))
    local room_id, returned_name = raw_room_identity(key, value)
    if room_id then
      local name = safe_device_name(room_id) or trim(returned_name)
      if name == "" then name = "Room " .. tostring(room_id) end
      local list_name = sanitise_list_value(name, "Room " .. tostring(room_id))
      local room = {
        id = room_id, name = name, list_name = list_name, slug = slugify(name),
        sources = {watch = {}, listen = {}}, favourites = {}, variable_ids = {},
        last_event = "none", last_command = "none"
      }
      discovered_rooms[#discovered_rooms + 1] = room
      discovered_by_id[room_id] = room
      name_counts[list_name] = (name_counts[list_name] or 0) + 1
      log("ROOM ID = " .. tostring(room_id)) log("ROOM NAME = " .. name)
    end
  end
  table.sort(discovered_rooms, function(a, b) return string.lower(a.name) < string.lower(b.name) end)
  if #discovered_rooms == 0 then
    log("ROOM COUNT = 0") log("ROOM LIST = <empty>") log("DEFAULT ROOM = <none>")
    update_property("Room Discovery Status", "0 rooms discovered") update_property("Discovered Rooms", "None")
    set_status("Error: No rooms discovered") return false
  end
  local list = {}
  for _, room in ipairs(discovered_rooms) do
    room.display = room.list_name .. " [" .. tostring(room.id) .. "]"
    discovered_by_display[room.display] = room
    list[#list + 1] = room.display
  end
  local list_string = table.concat(list, ",")
  log("ROOM COUNT = " .. tostring(#discovered_rooms)) log("ROOM LIST = " .. list_string)
  log("DEFAULT ROOM = <not used>; room exposure and source ownership are explicit")
  updating_room_property = true
  local list_ok, list_err = pcall(function() update_dynamic_room_lists(list_string) end)
  updating_room_property = false
  if not list_ok then
    log_error("Room list population failed: " .. tostring(list_err))
    update_property("Room Discovery Status", "List population failed") return false
  end
  update_property("Room Discovery Status", tostring(#discovered_rooms) .. " rooms discovered")
  update_property("Discovered Rooms", list_string)
  update_property("Control4 Rooms Discovered", #discovered_rooms)
  last_error = "None" update_property("Last Error", last_error)
  return true
end

local function expose_room(room)
  if not room or exposed_by_id[room.id] then return end
  exposed_rooms[#exposed_rooms + 1] = room
  exposed_by_id[room.id] = room
  local slug = room.slug
  if exposed_by_slug[slug] then slug = slug .. "-" .. tostring(room.id) end
  room.slug = slug
  exposed_by_slug[slug] = room
end

local function project_exposed_rooms()
  exposed_rooms, exposed_by_id, exposed_by_slug = {}, {}, {}
  for room_id, enabled in pairs(explicit_exposed_ids) do
    if enabled then expose_room(discovered_by_id[tonumber(room_id)]) end
  end
  table.sort(exposed_rooms, function(a, b) return string.lower(a.name) < string.lower(b.name) end)
  local names = {}
  for _, room in ipairs(exposed_rooms) do names[#names + 1] = room.name .. " [" .. tostring(room.id) .. "]" end
  update_property("Exposed Rooms", #names > 0 and table.concat(names, ", ") or "None")
  update_property("Configured Room Name", "Deprecated - not used")
  update_property("Configured Room ID", "None") update_property("Selected Room ID", "None")
  update_property("Room Resolution", tostring(#exposed_rooms) .. " rooms exposed")
  update_property("HA Rooms Exposed", #exposed_rooms)
end

local function build_exposed_rooms()
  load_exposed_rooms()
  project_exposed_rooms()
end

local function begin_subscription_hydration()
  storm_monitoring_active = false
  recent_room_events = {}
  if hydration_timer then hydration_timer:Cancel() hydration_timer = nil end
  log("initial room-variable hydration started; runtime storm counter paused")
end

local function arm_runtime_storm_monitoring()
  if hydration_timer then hydration_timer:Cancel() hydration_timer = nil end
  hydration_timer = C4:SetTimer(3000, function()
    hydration_timer = nil
    recent_room_events = {}
    storm_monitoring_active = true
    update_property("Room Events Last 10 Seconds", 0)
    log("initial room-variable hydration completed; runtime storm monitoring active")
  end, false)
end

local function configure_room_subscriptions()
  begin_subscription_hydration()
  C4:UnregisterAllVariableListeners()
  local wanted_names = {
    CURRENT_MEDIA_INFO = true, MEDIA_INFO = true, CURRENT_MEDIA = true, MEDIA_WALL_INFO = true,
    MEDIA_TITLE = true, MEDIA_ARTIST = true, MEDIA_ALBUM = true, ARTWORK_URL = true
  }
  for _, room in ipairs(discovered_rooms) do
    room.variable_ids = {}
    local variables = C4:GetDeviceVariables(room.id) or {}
    for id, info in pairs(variables) do
      local name = type(info) == "table" and info.name or nil
      local normalized = string.upper(tostring(name or "")):gsub("[^A-Z0-9]+", "_")
      if wanted_names[normalized] then room.variable_ids[normalized] = tonumber(id) end
    end
    local registered = {}
    for _, variable_id in ipairs(ROOM_VARIABLE_IDS) do
      if variable_id == 1056 then
        local ok = pcall(function() C4:RegisterVariableListener(room.id, variable_id) end)
        if ok then registered[variable_id] = true end
      else
        C4:RegisterVariableListener(room.id, variable_id) registered[variable_id] = true
      end
    end
    for _, variable_id in pairs(room.variable_ids) do
      if variable_id and not registered[variable_id] then C4:RegisterVariableListener(room.id, variable_id) end
    end
    log("room subscriptions configured: " .. room.name .. " [" .. tostring(room.id) .. "]")
  end
end

local function normalise_boolean(value)
  if type(value) == "boolean" then return value end
  local text = string.lower(trim(value))
  return text == "true" or text == "1" or text == "yes"
end

local function register_project_device(catalogue, raw_id, entry, parent)
  local device_id = tonumber(raw_id)
  if not device_id or type(entry) ~= "table" then return end
  parent = type(parent) == "table" and parent or {}
  local owner_device_id = tonumber(entry.ownerDeviceId or entry.ownerDeviceID or entry.parentDeviceId or
    entry.parentDeviceID or entry.parent_id or parent.deviceId or parent.deviceID or parent.id)
  local is_child_proxy = next(parent) ~= nil and owner_device_id ~= nil and owner_device_id ~= device_id
  catalogue[device_id] = {
    id = device_id,
    name = trim(entry.deviceName or entry.name or parent.deviceName or parent.name or ("Device " .. tostring(device_id))),
    driver = trim(entry.driverFileName or entry.c4iName or parent.driverFileName or parent.c4iName),
    model = trim(entry.model or parent.model),
    proxy_type = trim(entry.proxyType or entry.proxy_type or entry.c4Type or entry.type),
    room_id = tonumber(entry.roomId or entry.roomID or entry.room_id or parent.roomId or parent.roomID or parent.room_id),
    owner_device_id = owner_device_id,
    parent_device_id = owner_device_id,
    is_child_proxy = is_child_proxy,
    owner_driver = trim(entry.ownerDriverFileName or entry.parentDriverFileName or
      parent.driverFileName or parent.c4iName),
    owner_model = trim(entry.ownerModel or entry.parentModel or parent.model),
    owner_proxy_type = trim(entry.ownerProxyType or entry.parentProxyType or
      parent.proxyType or parent.proxy_type or parent.c4Type or parent.type)
  }
end

local function enumerate_project_devices()
  local ok, raw = pcall(function() return C4:GetDevices({}) end)
  if not ok or type(raw) ~= "table" then error("C4:GetDevices failed: " .. tostring(raw)) end
  DPSBridgeRuntime.device_enumeration_method = "empty_filter"
  if next(raw) == nil then
    DPSBridgeRuntime.log_standard(
      "project device enumeration: C4:GetDevices({}) returned zero devices; retrying documented optional-filter form")
    local fallback_ok, fallback = pcall(function() return C4:GetDevices() end)
    if not fallback_ok or type(fallback) ~= "table" then
      error("C4:GetDevices optional-filter fallback failed: " .. tostring(fallback))
    end
    raw = fallback
    DPSBridgeRuntime.device_enumeration_method = "omitted_filter_fallback"
  end
  if next(raw) == nil then
    error("C4:GetDevices returned zero devices with both empty and omitted filters")
  end
  local catalogue = {}
  for key, entry in pairs(raw) do
    if type(entry) == "table" then
      register_project_device(catalogue, entry.deviceId or entry.deviceID or entry.id or key, entry)
      for proxy_id, proxy in pairs(entry.proxies or {}) do register_project_device(catalogue, proxy_id, proxy, entry) end
      for protocol_id, protocol in pairs(entry.protocol or {}) do register_project_device(catalogue, protocol_id, protocol, entry) end
    end
  end
  return catalogue
end

local function collect_binding_entries(value, result, seen, depth, hinted_id)
  if type(value) ~= "table" or seen[value] or depth > 5 then return end
  seen[value] = true
  local binding_id = tonumber(value.bindingid or value.bindingId or value.bindingID or value.idBinding or value.id_binding)
  if not binding_id and (value.provider ~= nil or value.consumer ~= nil or value.class ~= nil) then
    binding_id = tonumber(hinted_id)
  end
  if binding_id then
    result[#result + 1] = {
      id = binding_id,
      provider = normalise_boolean(value.provider),
      consumer = normalise_boolean(value.consumer),
      class = trim(value.class or value.bindingClass or value.binding_class),
      name = trim(value.name or value.bindingName or value.binding_name),
      raw = safe_raw_value(value)
    }
  end
  for key, child in pairs(value) do
    if type(child) == "table" then collect_binding_entries(child, result, seen, depth + 1, key) end
  end
end

local function av_output_kind(binding_id)
  binding_id = tonumber(binding_id) or 0
  if binding_id >= 2000 and binding_id <= 2999 then return "watch" end
  if binding_id >= 4000 and binding_id <= 4999 then return "listen" end
  return nil
end

local function av_input_kind(binding_id)
  binding_id = tonumber(binding_id) or 0
  if binding_id >= 1000 and binding_id <= 1099 then return "watch" end
  if binding_id >= 3000 and binding_id <= 3099 then return "listen" end
  return nil
end

local function consumer_ids(raw)
  local found = {}
  if type(raw) ~= "table" then return found end
  for key, value in pairs(raw) do
    local device_id = nil
    if type(value) == "table" then
      device_id = tonumber(value.deviceid or value.deviceId or value.deviceID or value.idDevice or value.id)
    elseif tonumber(key) and type(value) == "string" then device_id = tonumber(key)
    elseif tonumber(value) then device_id = tonumber(value) end
    if device_id and device_id > 0 then found[device_id] = true end
  end
  return found
end

local function provider_ids(raw)
  if tonumber(raw) then return {[tonumber(raw)] = true} end
  return consumer_ids(raw)
end

local function add_topology_edge(graph, reverse, edge_seen, producer_id, consumer_id, binding, kind, direction)
  producer_id, consumer_id = tonumber(producer_id), tonumber(consumer_id)
  if not producer_id or not consumer_id or producer_id <= 0 or consumer_id <= 0 then return end
  local key = tostring(producer_id) .. ">" .. tostring(consumer_id) .. "|" .. tostring(kind)
  if edge_seen[key] then
    local existing = edge_seen[key]
    if type(existing) == "table" then
      existing.observed_directions = existing.observed_directions or {}
      existing.observed_directions[direction] = true
    end
    return
  end
  local edge = {
    producer = producer_id, consumer = consumer_id, binding_id = tonumber(binding.id) or 0,
    binding_type = kind .. "_" .. direction, binding_class = binding.class,
    binding_name = binding.name, discovery_direction = direction,
    observed_directions = {[direction] = true}
  }
  edge_seen[key] = edge
  graph[producer_id] = graph[producer_id] or {}
  graph[producer_id][#graph[producer_id] + 1] = edge
  reverse[consumer_id] = reverse[consumer_id] or {}
  reverse[consumer_id][#reverse[consumer_id] + 1] = edge
  if topology_verbose() then
    log("TOPOLOGY EDGE binding_id=" .. tostring(edge.binding_id) .. " binding_type=" .. edge.binding_type ..
      " producer_device=" .. tostring(producer_id) .. " consumer_device=" .. tostring(consumer_id) ..
      " direction=" .. direction)
  end
end

local function route_to_room(graph, start_id, room_id, source_kind, verbose)
  start_id = tonumber(start_id)
  local queue, position, visited = {{id = start_id, path = {}}}, 1, {[start_id] = true}
  if verbose then
    log("TOPOLOGY WALK starting_source_proxy=" .. tostring(start_id) .. " kind=" .. tostring(source_kind) ..
      " target_room=" .. tostring(room_id))
  end
  while position <= #queue do
    local current = queue[position]
    position = position + 1
    for _, edge in ipairs(graph[current.id] or {}) do
      local consumer_id = edge.consumer
      local allowed = edge.binding_type:find(source_kind, 1, true) ~= nil
      if allowed and verbose then
        log("TOPOLOGY WALK HOP binding_id=" .. tostring(edge.binding_id) .. " binding_type=" .. edge.binding_type ..
          " producer_device=" .. tostring(edge.producer) .. " consumer_device=" .. tostring(consumer_id) ..
          " next_hop=" .. tostring(consumer_id))
      end
      local metadata = topology_devices[consumer_id]
      if allowed and (consumer_id == room_id or (metadata and metadata.room_id == room_id)) then
        local path = {}
        for _, old_edge in ipairs(current.path) do path[#path + 1] = old_edge end
        path[#path + 1] = edge
        if verbose then
          log("TOPOLOGY WALK ROOM ENDPOINT room=" .. tostring(room_id) .. " endpoint_device=" ..
            tostring(consumer_id) .. " endpoint_name=" .. tostring(metadata and metadata.name or "room proxy"))
          log("TOPOLOGY WALK FINAL CANDIDATE source_proxy=" .. tostring(start_id) .. " kind=" ..
            tostring(source_kind) .. " routable=true hops=" .. tostring(#path))
        end
        return true, path
      end
      if allowed and not visited[consumer_id] then
        visited[consumer_id] = true
        local path = {}
        for _, old_edge in ipairs(current.path) do path[#path + 1] = old_edge end
        path[#path + 1] = edge
        queue[#queue + 1] = {id = consumer_id, path = path}
      end
    end
  end
  if verbose then
    log("TOPOLOGY WALK FINAL CANDIDATE source_proxy=" .. tostring(start_id) .. " kind=" ..
      tostring(source_kind) .. " routable=false reason=no documented binding path reached room endpoint")
  end
  return false, nil
end

-- Walk each physical/logical source once per signal kind and retain every room
-- endpoint it reaches. This uses the one cached project graph; it does not repeat
-- the DriverWorks binding enumeration for every room.
local function routes_to_rooms(graph, start_id, source_kind)
  start_id = tonumber(start_id)
  local queue, position, visited = {{id = start_id, path = {}}}, 1, {[start_id] = true}
  local routes = {}
  while position <= #queue do
    local current = queue[position]
    position = position + 1
    for _, edge in ipairs(graph[current.id] or {}) do
      if edge.binding_type:find(source_kind, 1, true) then
        local consumer_id, path = edge.consumer, {}
        for _, old_edge in ipairs(current.path) do path[#path + 1] = old_edge end
        path[#path + 1] = edge
        local metadata = topology_devices[consumer_id]
        local room_id = discovered_by_id[consumer_id] and consumer_id or (metadata and metadata.room_id)
        if room_id and discovered_by_id[tonumber(room_id)] and not routes[tonumber(room_id)] then
          routes[tonumber(room_id)] = path
        end
        if not visited[consumer_id] then
          visited[consumer_id] = true
          queue[#queue + 1] = {id = consumer_id, path = path}
        end
      end
    end
  end
  return routes
end

local function refresh_source_topology(reason)
  if topology_refresh_running then
    source_refresh_status = "Skipped: refresh already running"
    update_property("Source Refresh Status", source_refresh_status)
    log("STABILITY GUARD: recursive/concurrent topology refresh suppressed")
    return false
  end
  topology_refresh_running, topology_refresh_started_at = true, current_seconds()
  update_property("Topology Refresh Running", "Yes")
  last_source_refresh = os.date("%Y-%m-%d %H:%M:%S")
  source_refresh_status = "Scanning"
  update_property("Last Source Refresh", last_source_refresh)
  update_property("Source Refresh Status", source_refresh_status)
  log("source topology refresh started: reason=" .. tostring(reason or "unspecified"))
  local ok, err = xpcall(function()
    topology_devices = enumerate_project_devices()
    local graph, reverse, providers, binding_count, edge_seen, query_failure_count = {}, {}, {}, 0, {}, 0
    DPSBridgeRuntime.source_decisions = {}
    for device_id, metadata in pairs(topology_devices) do
      metadata.binding_signals, metadata.av_inputs, metadata.av_outputs = {}, 0, 0
      local bindings_ok, raw_bindings = pcall(function() return C4:GetBindingsByDevice(device_id) end)
      if bindings_ok and type(raw_bindings) == "table" then
        local bindings = {}
        collect_binding_entries(raw_bindings, bindings, {}, 0, nil)
        for _, binding in ipairs(bindings) do
          local output_kind = av_output_kind(binding.id)
          local input_kind = av_input_kind(binding.id)
          metadata.binding_signals[#metadata.binding_signals + 1] = tostring(binding.class) .. " " .. tostring(binding.name)
          if output_kind then metadata.av_outputs = metadata.av_outputs + 1 end
          if input_kind then metadata.av_inputs = metadata.av_inputs + 1 end
          if topology_verbose() then
            log("TOPOLOGY BINDING device=" .. tostring(device_id) .. " binding_id=" .. tostring(binding.id) ..
              " binding_type=" .. tostring(output_kind and (output_kind .. "_output") or
                (input_kind and (input_kind .. "_input") or "non_av")) ..
              " class=" .. tostring(binding.class) .. " name=" .. tostring(binding.name) ..
              " provider=" .. tostring(binding.provider) .. " consumer=" .. tostring(binding.consumer))
          end
          if output_kind then
            binding_count = binding_count + 1
            local consumers_ok, raw_consumers = pcall(function()
              return C4:GetBoundConsumerDevices(device_id, binding.id)
            end)
            if consumers_ok then
              for consumer_id, _ in pairs(consumer_ids(raw_consumers)) do
                add_topology_edge(graph, reverse, edge_seen, device_id, consumer_id, binding, output_kind, "output")
              end
            else
              query_failure_count = query_failure_count + 1
              if topology_verbose() then log("topology consumer query failed: device=" .. tostring(device_id) ..
                " binding=" .. tostring(binding.id) .. " error=" .. tostring(raw_consumers)) end
            end
            providers[device_id] = providers[device_id] or {kinds = {}, metadata = metadata}
            providers[device_id].kinds[output_kind] = true
          elseif input_kind then
            local provider_ok, raw_providers = pcall(function()
              return C4:GetBoundProviderDevice(device_id, binding.id)
            end)
            if provider_ok then
              for provider_id, _ in pairs(provider_ids(raw_providers)) do
                add_topology_edge(graph, reverse, edge_seen, provider_id, device_id, binding, input_kind, "input")
                local provider_metadata = topology_devices[provider_id] or {
                  id = provider_id, name = safe_device_name(provider_id) or ("Source " .. tostring(provider_id)),
                  driver = "", model = "", proxy_type = ""
                }
                providers[provider_id] = providers[provider_id] or {kinds = {}, metadata = provider_metadata}
                providers[provider_id].kinds[input_kind] = true
              end
            else
              query_failure_count = query_failure_count + 1
              if topology_verbose() then log("topology provider query failed: device=" .. tostring(device_id) ..
                " binding=" .. tostring(binding.id) .. " error=" .. tostring(raw_providers)) end
            end
          end
        end
      else
        query_failure_count = query_failure_count + 1
        if topology_verbose() then log("TOPOLOGY BINDING QUERY FAILED device=" .. tostring(device_id) ..
          " name=" .. tostring(metadata.name) .. " error=" .. tostring(raw_bindings)) end
      end
    end

    local classified_infrastructure_ids = {}
    for device_id, metadata in pairs(topology_devices) do
      local outgoing, incoming = #(graph[device_id] or {}), #(reverse[device_id] or {})
      local kind = "watch"
      if outgoing > 0 and tostring(graph[device_id][1].binding_type):find("listen", 1, true) then kind = "listen" end
      local input = {
        device_id = device_id, model = metadata.model,
        binding_context = table.concat(metadata.binding_signals or {}, " "),
        av_inputs = metadata.av_inputs, av_outputs = metadata.av_outputs,
        graph_in = incoming, graph_out = outgoing, downstream_edges = graph[device_id] or {}
      }
      local classification, eligible, reason, confidence, default_visible = DPSBridgeRuntime.classify_source(
        kind, metadata.name, metadata.driver, metadata.proxy_type, input, "binding_topology"
      )
      metadata.node_classification, metadata.node_source_eligible = classification, eligible
      metadata.node_classification_reason, metadata.node_confidence = reason, confidence
      metadata.node_default_visible = default_visible
      metadata.graph_in, metadata.graph_out = incoming, outgoing
      if not eligible and classification ~= "unknown" and (incoming > 0 or outgoing > 0) then
        classified_infrastructure_ids[device_id] = true
      end
    end

    topology_sources, rooms_scanned, watch_sources_found, listen_sources_found = {}, #discovered_rooms, 0, 0
    local graph_node_ids = {}
    for producer_id, edges in pairs(graph) do
      graph_node_ids[producer_id] = true
      for _, edge in ipairs(edges) do graph_node_ids[edge.consumer] = true end
    end
    topology_graph_node_count, topology_edge_count, topology_route_count, infrastructure_node_count, ambiguous_candidate_count =
      count_entries(graph_node_ids), count_entries(edge_seen), 0, 0, 0
    local infrastructure_ids, ambiguous_ids, eligible_candidate_ids = {}, {}, {}
    for _, room in ipairs(discovered_rooms) do topology_sources[room.id] = {watch = {}, listen = {}} end
    -- Classify every binding-discovered provider before deciding any downstream
    -- source boundary. Provider proxies are not guaranteed to have a standalone
    -- topology_devices record or a locally enumerated output binding.
    local provider_roles = {}
    for device_id, provider in pairs(providers) do
      provider_roles[device_id] = {}
      for kind, _ in pairs(provider.kinds) do
        local metadata, kind_outputs = provider.metadata, 0
        for _, edge in ipairs(graph[device_id] or {}) do
          if edge.binding_type:find(kind, 1, true) then kind_outputs = kind_outputs + 1 end
        end
        local role_input = {
          device_id = device_id, model = metadata.model,
          binding_context = table.concat(metadata.binding_signals or {}, " "),
          av_inputs = metadata.av_inputs, av_outputs = kind_outputs,
          graph_in = #(reverse[device_id] or {}), graph_out = kind_outputs,
          declared_av_outputs = metadata.av_outputs,
          downstream_edges = graph[device_id] or {}
        }
        local classification, eligible, reason, confidence, default_visible = DPSBridgeRuntime.classify_source(
          kind, metadata.name, metadata.driver, metadata.proxy_type, role_input, "binding_topology")
        provider_roles[device_id][kind] = {
          classification = classification, eligible = eligible, reason = reason,
          confidence = confidence, default_visible = default_visible,
          graph_in = role_input.graph_in, graph_out = kind_outputs, av_outputs = kind_outputs,
          declared_av_outputs = role_input.declared_av_outputs,
          downstream_edges = role_input.downstream_edges
        }
      end
    end
    DPSBridgeRuntime.topology_providers = providers
    DPSBridgeRuntime.topology_provider_roles = provider_roles
    -- A selectable source proxy may itself consume an upstream/control AV binding
    -- while providing the downstream signal selected by the room. Consequently,
    -- graph-root status is not source eligibility. Traverse every AV provider and
    -- let the independent classifier decide whether the provider is user-facing.
    for device_id, provider in pairs(providers) do
      for kind, _ in pairs(provider.kinds) do
        local metadata, role = provider.metadata, provider_roles[device_id][kind]
        local room_routes = routes_to_rooms(graph, device_id, kind)
        local downstream_room_ids = {}
        local reached_rooms = {}
        for room_id, path in pairs(room_routes) do
          downstream_room_ids[#downstream_room_ids + 1] = room_id
          reached_rooms[#reached_rooms + 1] = {
            id = room_id, name = discovered_by_id[room_id] and discovered_by_id[room_id].name or "unknown",
            hop_count = #path
          }
        end
        table.sort(downstream_room_ids)
        table.sort(reached_rooms, function(a, b) return tonumber(a.id) < tonumber(b.id) end)
        local upstream_media_helpers = {}
        for _, upstream_edge in ipairs(reverse[device_id] or {}) do
          local upstream_role = provider_roles[upstream_edge.producer] and provider_roles[upstream_edge.producer][kind]
          local upstream_provider = providers[upstream_edge.producer]
          local upstream = topology_devices[upstream_edge.producer] or
            (upstream_provider and upstream_provider.metadata)
          if upstream_edge.binding_type:find(kind, 1, true) and upstream and
              ((upstream_role and upstream_role.classification == "media_service") or
                DPSBridgeRuntime.is_media_helper(upstream.proxy_type, upstream)) then
            upstream_media_helpers[#upstream_media_helpers + 1] = upstream_edge.producer
          end
        end
        table.sort(upstream_media_helpers)
        local classification_input = {
          device_id = device_id, model = metadata.model,
          binding_context = table.concat(metadata.binding_signals or {}, " "),
          av_inputs = metadata.av_inputs, av_outputs = role.av_outputs,
          graph_in = role.graph_in, graph_out = role.graph_out,
          declared_av_outputs = role.declared_av_outputs,
          downstream_edges = role.downstream_edges,
          upstream_media_helper = #upstream_media_helpers > 0,
          room_route_present = #downstream_room_ids > 0
        }
        classification_input.media_service_driver,
          classification_input.provider_style_listen_input,
          classification_input.room_route_present =
          DPSBridgeRuntime.provider_style_media_service_evidence(kind, metadata.driver, classification_input)
        local dual_kind_evidence = DPSBridgeRuntime.dual_kind_receiver_service_evidence(
          device_id, graph, reverse, metadata)
        classification_input.dual_kind_receiver_service_child =
          dual_kind_evidence.dual_kind_receiver_service_child
        classification_input.watch_output_targets = dual_kind_evidence.watch_output_targets
        classification_input.listen_output_targets = dual_kind_evidence.listen_output_targets
        classification_input.same_receiver_target = dual_kind_evidence.same_receiver_target
        classification_input.upstream_watch_present = dual_kind_evidence.upstream_watch_present
        classification_input.upstream_listen_present = dual_kind_evidence.upstream_listen_present
        local classification, eligible, classification_reason, confidence, default_visible = DPSBridgeRuntime.classify_source(
          kind, metadata.name, metadata.driver, metadata.proxy_type, classification_input, "binding_topology")
        local candidate_type = #upstream_media_helpers > 0 and "downstream_source_boundary" or "av_provider"
        local rejection_branch = "accepted"
        if not eligible then
          if classification_reason == "intermediate AV graph position" then
            rejection_branch = "graph_in_and_graph_out_intermediate"
          elseif classification_reason == "terminal AV graph position" then
            rejection_branch = "terminal_graph_endpoint"
          elseif classification == "media_service" and kind == "watch" then
            rejection_branch = "watch_media_helper_not_selectable"
          else rejection_branch = "classify_source_" .. tostring(classification) end
        elseif #downstream_room_ids == 0 then rejection_branch = "no_room_route" end
        DPSBridgeRuntime.source_decisions[device_id] = DPSBridgeRuntime.source_decisions[device_id] or {}
        DPSBridgeRuntime.source_decisions[device_id][kind] = {
          classification_input = classification_input, classification = classification,
          confidence = confidence, selectable = eligible, candidate_type = candidate_type,
          candidate_added = eligible and #downstream_room_ids > 0,
          rejection_branch = rejection_branch, rejection_reason = eligible and "none" or classification_reason,
          upstream_helper_ids = upstream_media_helpers, rooms_reached = reached_rooms
        }
        if topology_verbose() and (role.graph_in > 0 or role.graph_out > 0 or classification == "media_service") then
          log("SOURCE BOUNDARY DECISION device_id=" .. tostring(device_id) ..
            " device_name=" .. tostring(metadata.name) .. " driver=" .. tostring(metadata.driver) ..
            " proxy_role=" .. tostring(metadata.proxy_type) .. " signal_kind=" .. tostring(kind) ..
            " incoming_edges=" .. tostring(role.graph_in) .. " outgoing_edges=" .. tostring(role.graph_out) ..
            " upstream_helper_ids=[" .. table.concat(upstream_media_helpers, ",") ..
            "] downstream_room_ids=[" .. table.concat(downstream_room_ids, ",") ..
            "] classification=" .. tostring(classification) .. " candidate_type=" .. candidate_type ..
            " selectable_boundary=" .. tostring(classification_input.upstream_media_helper) ..
            " accepted=" .. tostring(eligible) .. " rejection_reason=" ..
            tostring(eligible and "none" or classification_reason))
        end
        if topology_verbose() then
          for _, helper_id in ipairs(upstream_media_helpers) do
            local helper_role = provider_roles[helper_id] and provider_roles[helper_id][kind]
            local helper_metadata = (providers[helper_id] and providers[helper_id].metadata) or topology_devices[helper_id] or {}
            log("SOURCE BOUNDARY PROMOTION helper_id=" .. tostring(helper_id) ..
              " helper_role=" .. tostring(helper_role and helper_role.classification or helper_metadata.proxy_type) ..
              " downstream_device_id=" .. tostring(device_id) ..
              " downstream_device_role=" .. tostring(metadata.proxy_type) ..
              " room_reachable=" .. tostring(#downstream_room_ids > 0) ..
              " promotion_allowed=" .. tostring(eligible) .. " reason=" .. tostring(classification_reason))
          end
        end
        for room_id, path in pairs(room_routes) do
            local room = discovered_by_id[room_id]
            topology_route_count = topology_route_count + 1
            local service_key = nil
            if classification == "media_service" or classification == "favourite_group" then
              service_key = media_service_identity({
                device_id = device_id, name = metadata.name, driver = metadata.driver,
                proxy_type = metadata.proxy_type,
                binding_context = table.concat(metadata.binding_signals or {}, " "),
                classification = classification
              })
            end
            local item = {
              device_id = device_id,
              name = metadata.name ~= "" and metadata.name or ("Source " .. tostring(device_id)),
              proxy_type = metadata.proxy_type, driver = metadata.driver, model = metadata.model,
              origin = "binding_topology", routable = true,
              route_evidence = "documented AV binding path reaches room endpoint",
              route_hops = #path, route = path,
              classification = classification, source_eligible = eligible, default_visible = default_visible,
              classification_reason = classification_reason, confidence = confidence,
              upstream_media_helpers = upstream_media_helpers,
              physical_source_id = service_key and ("service:" .. service_key) or tostring(device_id)
            }
            topology_sources[room.id][kind][#topology_sources[room.id][kind] + 1] = item
            if eligible then
              eligible_candidate_ids[tostring(device_id)] = true
              if kind == "watch" then watch_sources_found = watch_sources_found + 1
              else listen_sources_found = listen_sources_found + 1 end
              log("SOURCE CANDIDATE ACCEPTED room=" .. room.name .. " kind=" .. kind .. " proxy=" ..
                tostring(device_id) .. " name=" .. item.name .. " class=" .. classification ..
                " confidence=" .. confidence .. " route_hops=" .. tostring(#path))
            elseif classification == "unknown" then ambiguous_ids[device_id] = true
            else infrastructure_ids[device_id] = true end
            if topology_verbose() then
              log("TOPOLOGY CANDIDATE room=" .. room.name .. " kind=" .. kind .. " proxy=" .. tostring(device_id) ..
                " name=" .. item.name .. " class=" .. classification .. " eligible=" .. tostring(eligible) ..
                " reason=" .. classification_reason .. " routable=true hops=" .. tostring(#path))
              if #upstream_media_helpers > 0 then
                log("TOPOLOGY SOURCE IDENTITY proxy=" .. tostring(device_id) ..
                  " upstream_media_helpers=[" .. table.concat(upstream_media_helpers, ",") ..
                  "] selected_identity=" .. tostring(eligible and device_id or "not user-facing"))
              end
            end
        end
      end
    end
    for _, room in ipairs(discovered_rooms) do
      table.sort(topology_sources[room.id].watch, function(a, b) return string.lower(a.name) < string.lower(b.name) end)
      table.sort(topology_sources[room.id].listen, function(a, b) return string.lower(a.name) < string.lower(b.name) end)
    end
    topology_graph, topology_reverse = graph, reverse
    DPSBridgeRuntime.refresh_diagnostic_source_list(providers, graph, reverse)
    for device_id, _ in pairs(infrastructure_ids) do classified_infrastructure_ids[device_id] = true end
    infrastructure_node_count, ambiguous_candidate_count = count_entries(classified_infrastructure_ids), count_entries(ambiguous_ids)
    source_refresh_status = "Completed: devices scanned=" .. tostring(count_entries(topology_devices)) ..
      ", graph nodes=" .. tostring(topology_graph_node_count) ..
      ", AV edges=" .. tostring(topology_edge_count) .. ", routes=" .. tostring(topology_route_count) ..
      "; eligible unique sources=" .. tostring(count_entries(eligible_candidate_ids)) ..
      ", Watch assignments=" .. tostring(watch_sources_found) .. ", Listen assignments=" .. tostring(listen_sources_found) ..
      "; infrastructure=" .. tostring(infrastructure_node_count) .. ", ambiguous=" .. tostring(ambiguous_candidate_count) ..
      ", query failures=" .. tostring(query_failure_count)
    source_refresh_status = source_refresh_status .. "; device enumeration=" ..
      tostring(DPSBridgeRuntime.device_enumeration_method or "unknown")
  end, DPSBridgeRuntime.traceback_error)
  if not ok then source_refresh_status = "Error: " .. tostring(err) end
  topology_refresh_duration = math.max(0, current_seconds() - (topology_refresh_started_at or current_seconds()))
  topology_refresh_running, topology_refresh_started_at = false, nil
  update_property("Topology Refresh Running", "No")
  update_property("Topology Refresh Duration", tostring(topology_refresh_duration) .. " seconds")
  update_property("Source Refresh Status", source_refresh_status)
  update_property("Rooms Scanned", rooms_scanned)
  update_property("Graph Nodes", topology_graph_node_count)
  update_property("AV Graph Edges", topology_edge_count)
  update_property("Topology Routes", topology_route_count)
  update_property("Infrastructure Nodes", infrastructure_node_count)
  update_property("Ambiguous Candidates", ambiguous_candidate_count)
  update_property("Watch Sources Found", watch_sources_found)
  update_property("Listen Sources Found", listen_sources_found)
  update_property("Control4 Rooms Discovered", #discovered_rooms)
  update_property("Control4 Rooms Scanned", rooms_scanned)
  update_property("HA Rooms Exposed", #exposed_rooms)
  DPSBridgeRuntime.log_standard("source refresh summary: " .. source_refresh_status)
  return ok
end

local function validate_effective_source_paths()
  for _, room in ipairs(discovered_rooms) do
    for _, kind in ipairs({"watch", "listen"}) do
      for _, source in ipairs(room.sources[kind]) do
        local reaches, path = route_to_room(topology_graph, source.device_id, room.id, kind, topology_verbose())
        if reaches then
          apply_source_origin(source, "binding_topology")
          source.route_hops = #path
        end
      end
    end
  end
end

local function validated_manual_source(kind, device_id)
  device_id = tonumber(device_id)
  local name = safe_device_name(device_id)
  if not name then return nil, "proxy does not resolve to a project device" end
  local metadata = topology_devices[device_id] or {device_id = device_id}
  local classification, eligible, reason = DPSBridgeRuntime.classify_source(
    kind, name, metadata.driver, metadata.proxy_type, metadata, "binding_topology")
  if not eligible then return nil, tostring(classification) .. ": " .. tostring(reason) end
  return metadata
end

local function configure_sources(refresh_graph)
  source_invalid_count = 0
  load_source_overrides()
  for _, room in ipairs(discovered_rooms) do room.sources = {watch = {}, listen = {}} end
  if refresh_graph ~= false then refresh_source_topology("room/source configuration") end
  for _, room in ipairs(discovered_rooms) do
    local inventory = topology_sources[room.id] or {watch = {}, listen = {}}
    for _, kind in ipairs({"watch", "listen"}) do
      for _, item in ipairs(inventory[kind]) do
        if item.source_eligible then
          add_source(room, kind, item.device_id, item.origin, item.name, item)
        end
      end
    end
  end
  load_learned_sources()
  for _, item in pairs(learned_sources) do
    local room = discovered_by_id[tonumber(item.room_id)]
    if room then
      if tonumber(item.device_id) == 100002 and not is_configured_favourite_provider(item.label) then
        log("persisted Digital Media routing observation excluded from selectable sources: room=" .. room.name ..
          " proxy=100002 label=" .. tostring(item.label))
      else
        if add_source(room, item.kind, item.device_id, "live_learned", item.label) then
          mark_source_assignment(room, item.kind, item.device_id, "persisted_assignment")
        end
      end
    end
  end
  for row in tostring(Properties["Room Source IDs"] or ""):gmatch("[^;\r\n]+") do
    local fields = {}
    for value in row:gmatch("[^|]+") do fields[#fields + 1] = trim(value) end
    local room, kind, device_id = DPSBridgeRuntime.find_room(fields[1], false), string.lower(fields[2] or ""), tonumber(fields[3])
    local metadata, validation_error = validated_manual_source(kind, device_id)
    if not (room and metadata and add_source(room, kind, device_id, "manual", fields[4], metadata)) then
      source_invalid_count = source_invalid_count + 1
      log("invalid source mapping: " .. row .. " reason=" .. tostring(validation_error or "invalid room/kind"))
    end
  end
  for _, room in ipairs(discovered_rooms) do refresh_current_sources(room) end
  validate_effective_source_paths()
  rebuild_physical_source_inventory()
  update_source_resolution_status()
end

local function rebuild_assignment_source_list()
  assignment_source_by_display = {}
  local values, seen = {}, {}
  local function consider(device_id, metadata)
    device_id = tonumber(device_id)
    if not device_id or device_id <= 0 or seen[device_id] then return end
    metadata = metadata or topology_devices[device_id] or {}
    local name = safe_device_name(device_id)
    if not name then return end
    local watch_class, watch_ok = DPSBridgeRuntime.classify_source("watch", name, metadata.driver, metadata.proxy_type, metadata, "binding_topology")
    local listen_class, listen_ok = DPSBridgeRuntime.classify_source("listen", name, metadata.driver, metadata.proxy_type, metadata, "binding_topology")
    if not watch_ok and not listen_ok then return end
    local display = sanitise_list_value(name, "Source " .. tostring(device_id)) .. " [" .. tostring(device_id) .. "]"
    assignment_source_by_display[display] = {
      device_id = device_id, name = name, watch = watch_ok, listen = listen_ok,
      watch_class = watch_class, listen_class = listen_class
    }
    seen[device_id], values[#values + 1] = true, display
  end
  for device_id, metadata in pairs(topology_devices) do consider(device_id, metadata) end
  for _, source in pairs(physical_sources) do consider(source.proxy_id, source) end
  table.sort(values, function(a, b) return string.lower(a) < string.lower(b) end)
  if #values == 0 then
    log("assignment source list is empty; no valid physical/logical source proxies were discovered")
    return
  end
  local ok, err = pcall(function() C4:UpdatePropertyList("Assignment Source", table.concat(values, ",")) end)
  if not ok then log_error("Unable to populate Assignment Source: " .. tostring(err)) end
end

function DPSBridgeRuntime.favourite_key(provider, favourite_id)
  return string.lower(trim(provider)) .. "|" .. string.lower(trim(favourite_id))
end

function DPSBridgeRuntime.broadcast_audio_record_info(media_id)
  if type(C4.MediaGetBroadcastAudioInfo) ~= "function" then
    return nil, "MediaGetBroadcastAudioInfo unavailable"
  end
  local ok, first, genre, description, name, image = pcall(function()
    return C4:MediaGetBroadcastAudioInfo(tonumber(media_id) or media_id)
  end)
  if not ok then return nil, tostring(first) end
  if type(first) == "table" then return first end
  return {location = first, genre = genre, description = description, name = name, image = image}
end

function DPSBridgeRuntime.merge_favourite_inventory(manual, discovered)
  local merged, by_key = {}, {}
  local function copy_favourite(source)
    local result = {}
    for key, value in pairs(source or {}) do result[key] = value end
    result.rooms = {}
    return result
  end
  for _, favourite in ipairs(discovered or {}) do
    local key = DPSBridgeRuntime.favourite_key(favourite.provider, favourite.id)
    if key ~= "|" and not by_key[key] then
      local item = copy_favourite(favourite)
      merged[#merged + 1], by_key[key] = item, item
    end
  end
  for _, favourite in ipairs(manual or {}) do
    local key = DPSBridgeRuntime.favourite_key(favourite.provider, favourite.id)
    local item = by_key[key]
    if item then
      item.name = favourite.name
      item.subtitle = favourite.subtitle or item.subtitle or ""
      item.provider = favourite.provider
      item.favourite_id, item.id = favourite.id, favourite.id
      item.origin = "manual+control4_media_database"
      item.manual_override = true
    else
      item = copy_favourite(favourite)
      item.origin = "manual"
      item.manual_override = true
      merged[#merged + 1], by_key[key] = item, item
    end
  end
  table.sort(merged, function(a, b)
    local an, bn = string.lower(tostring(a.name or "")), string.lower(tostring(b.name or ""))
    if an == bn then return tostring(a.id or "") < tostring(b.id or "") end
    return an < bn
  end)
  return merged
end

local function probe_online_media_favourites()
  local proxies, entries_seen, probes_ok, service_ids = {}, 0, 0, {}
  local discovered, discovered_by_key, invalid_records = {}, {}, 0
  for _, room in ipairs(discovered_rooms) do
    for _, source in ipairs(room.sources.listen) do
      local service_key = media_service_identity(source)
      if service_key == "tunein" or DPSBridgeRuntime.source_requires_favourite(room, source) then
        local proxy_id = tonumber(source.service_proxy_id or source.device_id)
        if proxy_id and proxy_id > 0 and proxy_id ~= 100002 then
          proxies[proxy_id] = source
          service_ids[tostring(proxy_id)] = true
        end
      end
    end
  end
  local ids = {}
  for proxy_id, _ in pairs(service_ids) do ids[#ids + 1] = proxy_id end
  table.sort(ids)
  update_property("TuneIn Direct Proxy Available", "No")
  update_property("TuneIn Favourite Requires Composer", "Yes")
  update_property("Composer Mapping Observable", "SDK cannot determine")
  for proxy_id, source in pairs(proxies) do
    local previous_context = nil
    pcall(function() previous_context = C4:MediaGetDeviceContext() end)
    local ok, stations = pcall(function()
      C4:MediaSetDeviceContext(proxy_id)
      return C4:MediaGetAllBroadcastAudio()
    end)
    if ok and type(stations) == "table" then
      probes_ok = probes_ok + 1
      for media_id, location in pairs(stations) do
        entries_seen = entries_seen + 1
        local info, info_error = DPSBridgeRuntime.broadcast_audio_record_info(media_id)
        local station_id = trim(type(info) == "table" and (info.location or location) or location)
        local title = trim(type(info) == "table" and (info.name or info.title) or "")
        if station_id:match("^[sS]%d+$") and title ~= "" then
          local key = DPSBridgeRuntime.favourite_key("TuneIn", station_id)
          if not discovered_by_key[key] then
            local item = {
              provider = "TuneIn", provider_proxy = proxy_id,
              id = station_id, favourite_id = station_id, name = title,
              subtitle = trim(info.subtitle or info.description or ""),
              control4_media_id = tonumber(media_id) or tostring(media_id),
              origin = "control4_media_database", scope = "global",
              control_method = "composer_fallback", availability = "unrouted", rooms = {}
            }
            discovered[#discovered + 1], discovered_by_key[key] = item, item
          end
          log("TUNEIN FAVOURITE DISCOVERED proxy=" .. tostring(proxy_id) ..
            " media_id=" .. tostring(media_id) .. " location=" .. station_id ..
            " title=" .. title .. " stable_key=" .. key .. " control_method=composer_fallback")
        else
          invalid_records = invalid_records + 1
          log("TUNEIN DATABASE RECORD REJECTED proxy=" .. tostring(proxy_id) ..
            " media_id=" .. tostring(media_id) .. " location=" .. station_id ..
            " reason=" .. (title == "" and ("title unavailable: " .. tostring(info_error or "empty metadata")) or
              "location is not a TuneIn station ID"))
        end
      end
    else
      log("ONLINE MEDIA DATABASE PROBE proxy=" .. tostring(proxy_id) .. " result=unavailable error=" .. tostring(stations))
    end
    pcall(function() C4:MediaSetDeviceContext(tonumber(previous_context) or 0) end)
  end
  table.sort(discovered, function(a, b) return string.lower(a.name) < string.lower(b.name) end)
  DPSBridgeRuntime.discovered_favourites = discovered
  tunein_probe_count = entries_seen
  tunein_probe_status = "service proxies=" .. (#ids > 0 and table.concat(ids, ",") or "none") .. "; " ..
    tostring(probes_ok) .. " media contexts read; " .. tostring(entries_seen) ..
    " broadcast-audio records; " .. tostring(#discovered) .. " TuneIn favourites discovered; " ..
    tostring(invalid_records) .. " invalid; database favourites use Composer Favourite Requested"
  update_property("TuneIn Discovery Status", tunein_probe_status)
  update_property("TuneIn Direct Proxy Available", "No")
  update_property("TuneIn Favourite Requires Composer", "Yes")
  update_property("Composer Mapping Observable", "SDK cannot determine")
  log("TuneIn/My Favorites inventory: " .. tunein_probe_status)
  return discovered
end

local function log_source_reconciliation()
  if not topology_verbose() then return end
  local evidence = {}
  local function source_evidence(proxy_id, name)
    local key = tostring(proxy_id)
    if not evidence[key] then
      evidence[key] = {
        proxy_id = proxy_id, name = name or safe_device_name(proxy_id) or ("Source " .. key),
        topology = {}, learned = {}, persisted = {}, manual = {}, final = {},
        classifications = {}, rejections = {}
      }
    end
    return evidence[key]
  end
  local function add_room(collection, room)
    if room then collection[tostring(room.id)] = room.name .. " [" .. tostring(room.id) .. "]" end
  end
  local function formatted(collection)
    local values = {}
    for _, value in pairs(collection) do values[#values + 1] = value end
    table.sort(values, function(a, b) return string.lower(a) < string.lower(b) end)
    return "[" .. table.concat(values, ", ") .. "]"
  end
  for _, room in ipairs(discovered_rooms) do
    local topology = topology_sources[room.id] or {watch = {}, listen = {}}
    for _, kind in ipairs({"watch", "listen"}) do
      for _, source in ipairs(topology[kind] or {}) do
        local item = source_evidence(source.device_id, source.name)
        add_room(item.topology, room)
        item.classifications[source.classification or "unknown"] = true
        if not source.source_eligible then item.rejections[source.classification_reason or "not source eligible"] = true end
      end
      for _, source in ipairs((room.sources or {})[kind] or {}) do
        local item = source_evidence(source.device_id, source.control4_name or source.name)
        add_room(item.final, room)
        item.classifications[source.classification or "unknown"] = true
        if source.live_session_assignment then add_room(item.learned, room) end
        if source.persisted_assignment then add_room(item.persisted, room) end
        local provenance = source.provenance or {}
        if provenance.manual or provenance.legacy then add_room(item.manual, room) end
        if not source.source_eligible then item.rejections[source.classification_reason or "not source eligible"] = true end
      end
    end
  end
  for _, persisted in pairs(learned_sources) do
    local item = source_evidence(persisted.device_id, persisted.label)
    add_room(item.persisted, discovered_by_id[tonumber(persisted.room_id)])
  end
  local keys = {}
  for key, item in pairs(evidence) do
    if next(item.final) or next(item.learned) or next(item.persisted) or next(item.manual) then
      keys[#keys + 1] = key
    end
  end
  table.sort(keys, function(a, b) return (tonumber(a) or 0) < (tonumber(b) or 0) end)
  for _, key in ipairs(keys) do
    local item, classifications, rejections = evidence[key], {}, {}
    for value, _ in pairs(item.classifications) do classifications[#classifications + 1] = value end
    for value, _ in pairs(item.rejections) do rejections[#rejections + 1] = value end
    table.sort(classifications) table.sort(rejections)
    log("SOURCE RECONCILE proxy=" .. tostring(item.proxy_id) .. " physical_source=" .. tostring(item.name) ..
      " persisted_rooms=" .. formatted(item.persisted) ..
      " learned_rooms=" .. formatted(item.learned) .. " topology_rooms=" .. formatted(item.topology) ..
      " manual_rooms=" .. formatted(item.manual) ..
      " classification=" .. (#classifications > 0 and table.concat(classifications, ",") or "unknown") ..
      " merge_decision=" .. (next(item.final) and "union retained" or "excluded") ..
      " rejection_reason=" .. (#rejections > 0 and table.concat(rejections, "; ") or "none") ..
      " final_rooms=" .. formatted(item.final))
  end
end

function DPSBridgeRuntime.parse_favourite_rows(value)
  local favourites, invalid, legacy = {}, 0, 0
  local seen = {}
  for row in tostring(value or ""):gmatch("[^;\r\n]+") do
    local fields = {}
    for field in (row .. "|"):gmatch("(.-)|") do fields[#fields + 1] = trim(field) end
    local name, provider, favourite_id, subtitle
    if string.lower(fields[1] or "") == "global" and #fields >= 5 then
      name, provider, favourite_id, subtitle = fields[2], fields[3], fields[4], fields[5]
    elseif #fields >= 4 then
      name, provider, favourite_id = fields[2], fields[3], fields[4]
      legacy = legacy + 1
      log("legacy room-qualified favourite globalised; stored room selector ignored: " .. tostring(fields[1]))
    elseif #fields >= 3 then
      name, provider, favourite_id = fields[1], fields[2], fields[3]
    end
    local key = DPSBridgeRuntime.favourite_key(provider, favourite_id)
    if name and name ~= "" and provider and provider ~= "" and favourite_id and favourite_id ~= "" and
        not seen[key] then
      favourites[#favourites + 1] = {
        name = name, provider = provider, id = favourite_id, favourite_id = favourite_id,
        subtitle = subtitle or "", scope = "global", control_method = "composer_fallback",
        availability = "unrouted", rooms = {}, origin = "manual", manual_override = true
      }
      seen[key] = true
    else
      invalid = invalid + 1
      log("invalid favourite mapping: " .. row)
    end
  end
  return favourites, invalid, legacy
end

function DPSBridgeRuntime.serialise_favourites(favourites)
  local rows = {}
  for _, favourite in ipairs(favourites or {}) do
    local subtitle = trim(favourite.subtitle)
    if subtitle ~= "" then
      rows[#rows + 1] = "global|" .. favourite.name .. "|" .. favourite.provider .. "|" ..
        favourite.id .. "|" .. subtitle
    else
      rows[#rows + 1] = favourite.name .. "|" .. favourite.provider .. "|" .. favourite.id
    end
  end
  return table.concat(rows, ";")
end

function DPSBridgeRuntime.refresh_favourite_selector(preferred_key)
  local values, item_by_display = {"None"}, {}
  DPSBridgeRuntime.favourite_by_display = {}
  for _, favourite in ipairs(global_favourites) do
    local display = sanitise_list_value(favourite.name, "Favourite") .. " [" ..
      sanitise_list_value(favourite.provider, "Provider") .. " / " .. favourite.id .. "]"
    local key = DPSBridgeRuntime.favourite_key(favourite.provider, favourite.id)
    values[#values + 1] = display
    DPSBridgeRuntime.favourite_by_display[display] = key
    item_by_display[display] = favourite
  end
  table.sort(values, function(a, b)
    if a == "None" then return true end
    if b == "None" then return false end
    return string.lower(a) < string.lower(b)
  end)
  local default_display = nil
  if preferred_key ~= "__none__" then
    for display, key in pairs(DPSBridgeRuntime.favourite_by_display) do
      if key == preferred_key then default_display = display break end
    end
    if not default_display then
      local current = tostring(property_value("Favourite Selection", ""))
      if DPSBridgeRuntime.favourite_by_display[current] then default_display = current end
    end
    if not default_display and #global_favourites > 0 then
      for _, display in ipairs(values) do if display ~= "None" then default_display = display break end end
    end
  end
  default_display = default_display or "None"
  local ok, err = pcall(function()
    C4:UpdatePropertyList("Favourite Selection", table.concat(values, ","), default_display)
  end)
  if not ok then log_error("Unable to populate Favourite Selection: " .. tostring(err)) end
  DPSBridgeRuntime.current_favourite_editor_key = DPSBridgeRuntime.favourite_by_display[default_display]
  local selected = item_by_display[default_display]
  update_property("Favourite Name", selected and selected.name or "")
  update_property("Favourite Provider", selected and selected.provider or "TuneIn")
  update_property("Favourite Provider ID", selected and selected.id or "")
  update_property("Favourite Subtitle", selected and selected.subtitle or "")
  log("Favourite Selection updated: count=" .. tostring(#global_favourites) ..
    " default=" .. default_display .. " stable_key=" ..
    tostring(DPSBridgeRuntime.current_favourite_editor_key or "none"))
end

local function configure_favourites(preferred_key)
  local mapped, invalid = 0, 0
  local available_assignments, available_rooms = 0, 0
  local legacy_count
  DPSBridgeRuntime.manual_favourites, invalid, legacy_count =
    DPSBridgeRuntime.parse_favourite_rows(Properties["Favourites"])
  probe_online_media_favourites()
  global_favourites = DPSBridgeRuntime.merge_favourite_inventory(
    DPSBridgeRuntime.manual_favourites, DPSBridgeRuntime.discovered_favourites)
  mapped = #global_favourites
  for _, room in ipairs(discovered_rooms) do room.favourites = {} end
  if legacy_count > 0 then
    updating_source_properties = true
    update_property("Favourites", DPSBridgeRuntime.serialise_favourites(DPSBridgeRuntime.manual_favourites))
    updating_source_properties = false
  end
  for _, room in ipairs(discovered_rooms) do
    local available_services = {}
    local room_available = false
    for _, source in ipairs(room.sources.listen or {}) do
      local service_key = media_service_identity(source)
      if service_key then available_services[service_key] = source.service_proxy_id or source.device_id end
    end
    for _, favourite in ipairs(global_favourites) do
      if available_services[slugify(favourite.provider)] then
        favourite.provider_proxy = favourite.provider_proxy or available_services[slugify(favourite.provider)]
        favourite.rooms[#favourite.rooms + 1] = tostring(room.id)
        favourite.availability = "available"
        room.favourites[#room.favourites + 1] = favourite
        available_assignments = available_assignments + 1
        room_available = true
      elseif topology_verbose() then
        log("GLOBAL FAVOURITE unavailable in room: provider=" .. tostring(favourite.provider) ..
          " id=" .. tostring(favourite.id) .. " room=" .. room.name ..
          " reason=no routable provider service relationship")
      end
    end
    if room_available then available_rooms = available_rooms + 1 end
    mark_favourite_groups(room)
  end
  DPSBridgeRuntime.refresh_favourite_selector(preferred_key)
  local status = tostring(mapped) .. " global favourites (" ..
    tostring(#DPSBridgeRuntime.discovered_favourites) .. " discovered, " ..
    tostring(#DPSBridgeRuntime.manual_favourites) .. " manual before merge); " .. tostring(available_assignments) ..
    " routed room assignments across " .. tostring(available_rooms) .. " rooms; " .. tostring(invalid) .. " invalid"
  rebuild_physical_source_inventory()
  rebuild_online_media_services()
  rebuild_assignment_source_list()
  update_source_resolution_status()
  log_source_reconciliation()
  arm_runtime_storm_monitoring()
  update_property("Favourite Mapping Status", status) log("favourite mapping status: " .. status)
end

reload_room_configuration = function()
  if not enumerate_rooms() then return false end
  build_exposed_rooms()
  configure_room_subscriptions()
  configure_sources()
  configure_favourites()
  update_operational_status()
  for _, room in ipairs(exposed_rooms) do send_sse_room(room) end
  return true
end

function DPSBridgeRuntime.list_rooms()
  if not enumerate_rooms() then return false end
  log("========== Available Control4 Rooms ==========")
  for _, room in ipairs(discovered_rooms) do log("ROOM ID = " .. tostring(room.id)) log("ROOM NAME = " .. room.name) end
  log("==============================================")
  build_exposed_rooms() configure_room_subscriptions() configure_sources() configure_favourites()
  return true
end

-- DriverWorks forbids C4:UpdateProperty during OnDriverInit. Keep that callback
-- limited to callback/variable registration and perform all visible property
-- initialization after Director enters OnDriverLateInit.
function DPSBridgeRuntime.initialize_visible_properties()
  update_property("Driver Version", VERSION) update_property("Room Discovery Status", "Waiting for discovery")
  update_property("Room Exposure Removal Armed", "No")
  update_property("Discovered Rooms", "None") update_property("Exposed Rooms", "None") update_property("Last Error", last_error)
  update_property("Last Source Refresh", last_source_refresh) update_property("Source Refresh Status", source_refresh_status)
  update_property("Rooms Scanned", 0) update_property("Watch Sources Found", 0) update_property("Listen Sources Found", 0)
  update_property("Live-learned Sources", "Watch=0; Listen=0")
  update_property("Manual/Legacy Sources", "Watch=0; Listen=0")
  update_property("Effective Sources", "Watch=0; Listen=0")
  update_property("Graph Nodes", 0) update_property("AV Graph Edges", 0) update_property("Topology Routes", 0)
  update_property("Infrastructure Nodes", 0) update_property("Ambiguous Candidates", 0)
  update_property("Unique Physical/Logical Sources", 0)
  update_property("Unique Physical Watch Sources", 0) update_property("Unique Physical Listen Sources", 0)
  update_property("Room/Watch Assignments", 0) update_property("Room/Listen Assignments", 0)
  update_property("TuneIn Discovery Status", tunein_probe_status)
  update_property("Last Favourite Dispatch", last_favourite_dispatch)
  update_property("Control4 Rooms Discovered", 0) update_property("Control4 Rooms Scanned", 0)
  update_property("HA Rooms Exposed", 0)
  update_property("TuneIn Direct Proxy Available", "No")
  update_property("TuneIn Favourite Requires Composer", "Yes")
  update_property("Composer Mapping Observable", "SDK cannot determine")
  update_property("Online Media Services Discovered", 0)
  update_property("Online Media Services", "None")
  update_health_properties(true)
  DPSBridgeRuntime.configure_composer_property_visibility()
  set_status("Initialising")
end

function DPSBridgeRuntime.configure_composer_property_visibility()
  local always_hidden = {
    "Bridged Room", "Room Exposure", "Additional Room IDs", "Room Source IDs",
    "Selected Room ID", "Configured Room Name", "Configured Room ID", "Room Resolution",
    "Watch Sources", "Listen Sources"
  }
  local advanced_only = {
    "Diagnostic Source", "Discovery Reset Armed", "Assignment Room", "Assignment Source",
    "Assignment Kind", "Source Classification Overrides", "Source Refresh Status", "Rooms Scanned", "Watch Sources Found",
    "Listen Sources Found", "Live-learned Sources", "Manual/Legacy Sources", "Effective Sources",
    "Graph Nodes", "AV Graph Edges", "Topology Routes", "Infrastructure Nodes", "Ambiguous Candidates",
    "Unique Physical/Logical Sources", "Unique Physical Watch Sources", "Unique Physical Listen Sources",
    "Room/Watch Assignments", "Room/Listen Assignments", "Last Favourite Dispatch",
    "Control4 Rooms Discovered", "Control4 Rooms Scanned", "HA Rooms Exposed",
    "Topology Refresh Running", "Topology Refresh Duration", "Last Command", "Last Command Timestamp",
    "Last Command Target", "Commands Last 10 Seconds", "Room Events Last 10 Seconds",
    "Active HTTP Clients", "Active SSE Clients", "Callback Re-entry Count", "Last Source Selection",
    "TuneIn Direct Proxy Available", "TuneIn Favourite Requires Composer", "Composer Mapping Observable",
    "Online Media Services Discovered", "Online Media Services"
  }
  for _, property_name in ipairs(always_hidden) do C4:SetPropertyAttribs(property_name, 1) end
  local advanced_attribute = property_enabled("Diagnostic Level", "Verbose") and 0 or 1
  for _, property_name in ipairs(advanced_only) do C4:SetPropertyAttribs(property_name, advanced_attribute) end
  DPSBridgeRuntime.log_standard("Composer property visibility configured: advanced=" ..
    tostring(advanced_attribute == 0 and "visible" or "hidden") ..
    "; legacy and low-level counters retained internally")
end

function OnDriverInit(driver_init_type)
  local allow_ok, allow_err = pcall(function() C4:AllowExecute(true) end)
  if allow_ok then DPSBridgeRuntime.log_standard("driver startup: Lua loaded; Composer output enabled")
  else log_error("C4:AllowExecute(true) failed: " .. tostring(allow_err)) end
  DPSBridgeRuntime.log_standard("driver startup: OnDriverInit entered") log("driver init type: " .. tostring(driver_init_type or "not supplied"))
  protected("OnDriverInit variables", function()
    C4:AddVariable("Last Favourite ID", "", "STRING", true, false)
    C4:AddVariable("Last Favourite Name", "", "STRING", true, false)
    C4:AddVariable("Last Favourite Room ID", "", "STRING", true, false)
    C4:AddVariable("Last Favourite Room Name", "", "STRING", true, false)
    C4:AddVariable("Last Favourite Provider", "", "STRING", true, false)
    C4:AddVariable("Target Room ID", "", "STRING", true, false)
    C4:AddVariable("Target Room Name", "", "STRING", true, false)
    C4:AddVariable("Provider", "", "STRING", true, false)
    C4:AddVariable("Favourite ID", "", "STRING", true, false)
    C4:AddVariable("Favourite Name", "", "STRING", true, false)
  end)
  log("OnDriverInit completed")
end

function OnDriverLateInit(driver_init_type)
  DPSBridgeRuntime.log_standard("driver startup: OnDriverLateInit entered") log("driver late init type: " .. tostring(driver_init_type or "not supplied"))
  property_updates_allowed = true
  local token_ok = protected("API token initialisation", DPSBridgeRuntime.ensure_api_token)
  protected("visible property initialisation", DPSBridgeRuntime.initialize_visible_properties)
  if not token_ok then
    log_error("API token initialisation failed; listener will not start without authentication")
    set_status("Error: API token initialisation failed")
    return
  end
  protected("bridge listener startup", function() start_server("OnDriverLateInit") end)
  protected("multi-room discovery and configuration", reload_room_configuration)
  protected("SSE heartbeat timer", function()
    heartbeat_timer = C4:SetTimer(25000, function()
      for handle, _ in pairs(sse_clients) do C4:ServerSend(handle, ": keepalive\n\n") end
    end, true)
  end)
  update_operational_status() log("OnDriverLateInit completed")
end

function OnDriverDestroyed()
  log("OnDriverDestroyed entered")
  protected("driver shutdown", function()
    if heartbeat_timer then heartbeat_timer:Cancel() heartbeat_timer = nil end
    if hydration_timer then hydration_timer:Cancel() hydration_timer = nil end
    C4:UnregisterAllVariableListeners() stop_server("OnDriverDestroyed", true)
  end)
end

function OnPropertyChanged(name)
  if HEALTH_PROPERTY_NAMES[name] then return end
  log("property changed: " .. tostring(name) .. (name == "API Token" and " (value redacted)" or ""))
  if DPSBridgeRuntime.discovery_reset_in_progress then
    log("property callback deferred during armed discovery reset: " .. tostring(name))
    return
  end
  if internal_source_property_values[name] ~= nil then
    local expected = internal_source_property_values[name]
    internal_source_property_values[name] = nil
    if tostring(Properties[name] or "") == tostring(expected) then
      log("internal learned-source property reflection acknowledged without topology reload: " .. tostring(name))
      return
    end
  end
  if name == "Bridge Enabled" or name == "Listening Port" then
    protected("property listener reconfiguration", function() start_server("property " .. name) end)
  elseif name == "API Token" then
    log("API token changed (value redacted)")
    if not DPSBridgeRuntime.updating_api_token_property then
      protected("API token property reconciliation", function() DPSBridgeRuntime.ensure_api_token(true) end)
    end
  elseif name == "Bridged Room" and updating_room_property then return
  elseif name == "Bridged Room" then
    log("Bridged Room is deprecated and does not alter exposure, sources, favourites, or TuneIn ownership")
  elseif name == "Diagnostic Level" then
    protected("Composer property visibility", DPSBridgeRuntime.configure_composer_property_visibility)
  elseif name == "Favourite Selection" then
    protected("Favourite editor selection", DPSBridgeRuntime.load_favourite_editor_selection)
  elseif updating_source_properties and (name == "Room Source IDs" or name == "Watch Sources" or
      name == "Listen Sources" or name == "Favourites") then return
  elseif name == "Favourites" then
    protected("global favourite reconfiguration", configure_favourites)
  elseif name == "Room Source IDs" or name == "Source Classification Overrides" then
    protected("multi-room property reconfiguration", reload_room_configuration)
  end
end

function OnServerStatusChanged(port, status)
  log("OnServerStatusChanged: port=" .. tostring(port) .. " status=" .. tostring(status))
  if status == "ONLINE" then
    server_port = tonumber(port) or server_port
    listener_state = "online"
    if tostring(last_error):find("^listener error:") then
      last_error = "None"
      update_property("Last Error", last_error)
      log("cleared stale listener error after ONLINE confirmation")
    end
    update_operational_status()
    DPSBridgeRuntime.log_standard("listener started: online port=" .. tostring(server_port))
  else listener_state = tostring(status or "unknown") log_error("listener error: " .. listener_state) set_status("Error: listener " .. listener_state) end
end

function OnServerConnectionStatusChanged(handle, port, status, client_address)
  log("client connection status: handle=" .. tostring(handle) .. " port=" .. tostring(port) .. " status=" .. tostring(status) .. " client=" .. tostring(client_address or "unknown"))
  if status == "ONLINE" then
    clients[handle] = {buffer = "", address = client_address} log("incoming client connected: handle=" .. tostring(handle))
  else
    if sse_clients[handle] then log("SSE client disconnected: handle=" .. tostring(handle)) end
    clients[handle] = nil sse_clients[handle] = nil log("incoming client disconnected: handle=" .. tostring(handle))
  end
  update_health_properties(true)
end

function OnServerDataIn(handle, data, client_address, client_port)
  log("inbound LAN data: handle=" .. tostring(handle) .. " client=" .. tostring(client_address) .. ":" .. tostring(client_port) .. " bytes=" .. tostring(#data))
  if not DPSBridgeRuntime.ip_allowed(client_address) then fail(handle, "403 Forbidden", "client_ip_not_allowed") return end
  local client = clients[handle]
  if not client then return end
  client.buffer = client.buffer .. data
  if #client.buffer > MAX_REQUEST_BYTES + 8192 then fail(handle, "413 Payload Too Large", "payload_too_large") return end
  local ok = xpcall(function() DPSBridgeRuntime.try_request(handle) end, DPSBridgeRuntime.traceback_error)
  if not ok and clients[handle] then fail(handle, "503 Service Unavailable", "room_unavailable") end
end

function OnWatchedVariableChanged(id_device, id_variable, value)
  local room = discovered_by_id[tonumber(id_device)]
  if not room then return end
  room.last_variable_values = room.last_variable_values or {}
  local previous_value = room.last_variable_values[tonumber(id_variable)]
  room.last_variable_values[tonumber(id_variable)] = value
  if not storm_monitoring_active then
    room.last_event = "initial hydration variable=" .. tostring(id_variable)
    return
  end
  callback_depth = callback_depth + 1
  if callback_depth > 1 then
    callback_reentry_count = callback_reentry_count + 1
    update_health_properties()
    if callback_reentry_count == 1 or callback_reentry_count % 10 == 0 then
      log("STABILITY GUARD: re-entrant room callback suppressed for room=" .. room.name ..
        " total=" .. tostring(callback_reentry_count))
    end
    callback_depth = callback_depth - 1
    return
  end
  local event_count = record_activity("events")
  update_health_properties()
  room.last_event = os.date("%Y-%m-%d %H:%M:%S") .. " variable=" .. tostring(id_variable)
  if event_count > 50 then
    callback_depth = callback_depth - 1
    return
  end
  room.last_feedback_variable = tonumber(id_variable)
  if FAVOURITE_FEEDBACK_VARIABLES[tonumber(id_variable)] then
    local function diagnostic_value(item)
      local result = tostring(item == nil and "<nil>" or item):gsub("[%c]+", " ")
      return #result > 400 and (result:sub(1, 400) .. "...") or result
    end
    local selected_id, audio_id = current_device_ids(room)
    local raw_media, media_title = media_metadata(room)
    local evidence = DPSBridgeRuntime.media_evidence_text(raw_media)
    local provider = evidence:find("tunein", 1, true) and "TuneIn" or "unavailable"
    local station = current_favourite(room, raw_media) or "unavailable"
    local media_id = type(raw_media) == "table" and
      (raw_media.media_id or raw_media.mediaId or raw_media.id) or
      tostring(raw_media or ""):match("<media[_%-]?id[^>]*>(.-)</media[_%-]?id>")
    log("TUNEIN ROOM FEEDBACK room=" .. room.name .. " variable_id=" .. tostring(id_variable) ..
      " variable_meaning=" .. FAVOURITE_FEEDBACK_VARIABLES[tonumber(id_variable)] ..
      " old_value=" .. diagnostic_value(previous_value) .. " new_value=" .. diagnostic_value(value) ..
      " selected_proxy=" .. tostring(selected_id) .. " audio_proxy=" .. tostring(audio_id) ..
      " room_state=" .. (truthy(room_get_variable(room, 1010)) and "on" or "off") ..
      " media_provider=" .. provider .. " media_station=" .. station ..
      " media_title=" .. diagnostic_value(media_title or "unavailable") ..
      " media_id=" .. diagnostic_value(media_id or "unavailable"))
  end
  if topology_verbose() then log("Control4 room event received: room=" .. room.name .. " " .. room.last_event) end
  local ok = xpcall(function() send_sse_room(room) end, DPSBridgeRuntime.traceback_error)
  if not ok then log_error("Unable to publish room event over SSE for " .. room.name) end
  room.last_feedback_variable = nil
  callback_depth = callback_depth - 1
end

function DPSBridgeRuntime.environment_value(callback)
  local ok, value = pcall(callback)
  return ok and tostring(value) or "unavailable"
end

-- local function dump_diagnostics() (namespaced)
function DPSBridgeRuntime.dump_diagnostics()
  local lines = {
    "========== DP-Solutions Control4 HA Bridge Diagnostics ==========", "driver version: " .. VERSION,
    "controller system type: " .. DPSBridgeRuntime.environment_value(function() return C4:GetSystemType() end),
    "controller address: " .. DPSBridgeRuntime.environment_value(function() return C4:GetControllerNetworkAddress() end),
    "bridge enabled: " .. tostring(Properties["Bridge Enabled"]), "requested port: " .. tostring(Properties["Listening Port"]),
    "listener state: " .. listener_state, "current status: " .. current_status,
    "last startup attempt: " .. last_startup_attempt, "last error: " .. last_error,
    "active HTTP clients: " .. tostring(count_entries(clients)), "active SSE clients: " .. tostring(count_entries(sse_clients)),
    "CONTROL4 ROOMS DISCOVERED = " .. tostring(#discovered_rooms),
    "CONTROL4 ROOMS SCANNED = " .. tostring(rooms_scanned),
    "HA ROOMS EXPOSED = " .. tostring(#exposed_rooms),
    "exposed rooms: " .. tostring(Properties["Exposed Rooms"] or "None"),
    "source-resolution status: " .. tostring(Properties["Source Resolution Status"] or "unknown"),
    "last source refresh: " .. last_source_refresh, "source refresh status: " .. source_refresh_status,
    "rooms scanned: " .. tostring(rooms_scanned), "Watch sources found: " .. tostring(watch_sources_found),
    "Listen sources found: " .. tostring(listen_sources_found),
    "Topology-discovered Watch = " .. tostring(watch_sources_found),
    "Topology-discovered Listen = " .. tostring(listen_sources_found),
    "Live-learned Watch = " .. tostring(live_learned_watch),
    "Live-learned Listen = " .. tostring(live_learned_listen),
    "Manual/legacy Watch = " .. tostring(fallback_watch),
    "Manual/legacy Listen = " .. tostring(fallback_listen),
    "Effective Watch sources = " .. tostring(effective_watch),
    "Effective Listen sources = " .. tostring(effective_listen),
    "DEVICES SCANNED = " .. tostring(count_entries(topology_devices)),
    "GRAPH NODES = " .. tostring(topology_graph_node_count),
    "AV GRAPH EDGES = " .. tostring(topology_edge_count),
    "ROUTES = " .. tostring(topology_route_count),
    "INFRASTRUCTURE NODES = " .. tostring(infrastructure_node_count),
    "AMBIGUOUS CANDIDATES = " .. tostring(ambiguous_candidate_count),
    "UNIQUE PHYSICAL/LOGICAL SOURCES = " .. tostring(unique_physical_total),
    "UNIQUE PHYSICAL WATCH SOURCES = " .. tostring(unique_physical_watch),
    "UNIQUE PHYSICAL LISTEN SOURCES = " .. tostring(unique_physical_listen),
    "ROOM/WATCH ASSIGNMENTS = " .. tostring(room_watch_assignments),
    "ROOM/LISTEN ASSIGNMENTS = " .. tostring(room_listen_assignments),
    "TuneIn discovery status: " .. tunein_probe_status,
    "TuneIn generic media entries: " .. tostring(tunein_probe_count),
    "last favourite dispatch: " .. last_favourite_dispatch,
    "TuneIn direct proxy available: " .. tostring(Properties["TuneIn Direct Proxy Available"] or "No"),
    "TuneIn favourite requires Composer mapping: " .. tostring(Properties["TuneIn Favourite Requires Composer"] or "Yes"),
    "Composer mapping detected/observable: " .. tostring(Properties["Composer Mapping Observable"] or "SDK cannot determine"),
    "ONLINE MEDIA SERVICES DISCOVERED = " .. tostring(online_media_service_count),
    "online media services: " .. tostring(Properties["Online Media Services"] or "None"),
    "last command: " .. last_global_command, "command timestamp: " .. last_global_command_at,
    "command target: " .. last_global_command_target,
    "commands in last 10 seconds: " .. tostring(activity_count("commands")),
    "room events in last 10 seconds: " .. tostring(activity_count("events")),
    "topology refresh running: " .. tostring(topology_refresh_running),
    "topology refresh duration: " .. tostring(topology_refresh_duration) .. " seconds",
    "callback recursion/re-entry count: " .. tostring(callback_reentry_count),
    "last source selection: " .. last_source_selection,
    "favourite mapping status: " .. tostring(Properties["Favourite Mapping Status"] or "unknown"),
    "last request path: " .. last_request_path, "last request result: " .. last_request_result
  }
  for _, line in ipairs(lines) do log(line) end
  for _, room in ipairs(discovered_rooms) do
    log("ROOM DIAGNOSTIC name=" .. room.name .. " id=" .. tostring(room.id) .. " slug=" .. room.slug ..
      " last_event=" .. room.last_event .. " last_command=" .. room.last_command ..
      " watch=" .. tostring(#room.sources.watch) .. " listen=" .. tostring(#room.sources.listen) ..
      " favourites=" .. tostring(#room.favourites))
    for _, kind in ipairs({"watch", "listen"}) do
      for _, source in ipairs(room.sources[kind]) do
        log("SOURCE TOPOLOGY room=" .. room.name .. " kind=" .. kind .. " proxy=" .. tostring(source.device_id) ..
          " name=" .. tostring(source.name) .. " control4_name=" .. tostring(source.control4_name) ..
          " driver=" .. tostring(source.driver or "unknown") .. " classification=" ..
          tostring(source.classification) .. " confidence=" .. tostring(source.confidence) ..
          " default_visible=" .. tostring(source.default_visible) .. " origin=" .. tostring(source.origin) ..
          " provenance=" .. json_encode(source.provenance or {}) .. " routable=" .. tostring(source.routable) ..
          " route_evidence=" .. tostring(source.route_evidence))
      end
    end
  end
  for _, source in ipairs(DPSBridgeRuntime.physical_source_payload()) do
    local room_names = {}
    for _, room in ipairs(source.available_rooms or {}) do room_names[#room_names + 1] = room.name end
    log("PHYSICAL SOURCE name=" .. tostring(source.control4_name) .. " proxy=" .. tostring(source.proxy_id) ..
      " kind=" .. tostring(source.source_kind) .. " classification=" .. tostring(source.classification) ..
      " AVAILABLE TO: " .. (#room_names > 0 and table.concat(room_names, ", ") or "None"))
  end
  for _, service in ipairs(online_media_service_payload()) do
    local proxy_ids, room_names = {}, {}
    for _, proxy in ipairs(service.proxies or {}) do proxy_ids[#proxy_ids + 1] = tostring(proxy.id) end
    for _, room in ipairs(service.available_rooms or {}) do room_names[#room_names + 1] = room.name .. " [" .. room.id .. "]" end
    log("ONLINE MEDIA SERVICE name=" .. tostring(service.name) .. " provider_id=" .. tostring(service.provider_id) ..
      " provider_proxies=[" .. table.concat(proxy_ids, ",") .. "] Digital_Media_infrastructure=100002" ..
      " availability=[" .. table.concat(room_names, ", ") .. "] direct_control=" ..
      tostring(service.direct_control_supported) .. " favourites=" .. tostring(#(service.favourites or {})) ..
      " composer_fallback=" .. tostring(service.composer_fallback_required) ..
      " adapter=" .. tostring(service.provider_adapter))
  end
  if topology_verbose() then
    for producer_id, edges in pairs(topology_graph) do
      for _, edge in ipairs(edges) do
        log("VERBOSE TOPOLOGY ROUTE EDGE producer=" .. tostring(producer_id) ..
          " consumer=" .. tostring(edge.consumer) .. " binding_id=" .. tostring(edge.binding_id) ..
          " binding_type=" .. tostring(edge.binding_type) .. " class=" .. tostring(edge.binding_class) ..
          " name=" .. tostring(edge.binding_name))
      end
    end
  end
  log("===============================================================")
end

function DPSBridgeRuntime.refresh_exposure_runtime()
  -- Runtime actions already changed the authoritative in-memory set. Persist
  -- writes are asynchronous, so an immediate re-read can return stale state.
  project_exposed_rooms()
  update_operational_status()
  for _, room in ipairs(exposed_rooms) do send_sse_room(room) end
end

function DPSBridgeRuntime.selected_exposure_room()
  return exposure_room_by_display[tostring(Properties["Exposure Room"] or "")]
end

function DPSBridgeRuntime.set_room_source_rows(rows)
  local value = table.concat(rows, ";")
  updating_source_properties = true
  internal_source_property_values["Room Source IDs"] = value
  update_property("Room Source IDs", value)
  updating_source_properties = false
  configure_sources(false)
  configure_favourites()
  update_operational_status()
end

function DPSBridgeRuntime.source_assignment_rows()
  local rows = {}
  for row in tostring(Properties["Room Source IDs"] or ""):gmatch("[^;\r\n]+") do rows[#rows + 1] = trim(row) end
  return rows
end

function DPSBridgeRuntime.add_exposed_room_action()
  local room = DPSBridgeRuntime.selected_exposure_room()
  if not room then log_error("Add Exposed Room requires a valid Exposure Room selection") return end
  local previously_exposed = explicit_exposed_ids[room.id] == true
  explicit_exposed_ids[room.id] = true
  if not persist_exposed_rooms() then
    explicit_exposed_ids[room.id] = previously_exposed and true or nil
    return false
  end
  DPSBridgeRuntime.refresh_exposure_runtime()
  DPSBridgeRuntime.log_standard("room exposure added room=" .. room.name .. " id=" .. tostring(room.id))
  log("explicit room exposure added: " .. room.name .. " [" .. tostring(room.id) .. "]")
  return true
end

local function copy_exposed_room_ids()
  local result = {}
  for room_id, enabled in pairs(explicit_exposed_ids) do
    if enabled then result[room_id] = true end
  end
  return result
end

function DPSBridgeRuntime.expose_rooms_action(with_media_only)
  local previous = copy_exposed_room_ids()
  local matched, added = 0, 0
  for _, room in ipairs(discovered_rooms) do
    local has_media = #((room.sources or {}).watch or {}) > 0 or #((room.sources or {}).listen or {}) > 0
    if not with_media_only or has_media then
      matched = matched + 1
      if not explicit_exposed_ids[room.id] then added = added + 1 end
      explicit_exposed_ids[room.id] = true
    end
  end
  if not persist_exposed_rooms() then
    explicit_exposed_ids = previous
    return false
  end
  DPSBridgeRuntime.refresh_exposure_runtime()
  local mode = with_media_only and "rooms with media" or "all discovered rooms"
  DPSBridgeRuntime.log_standard("bulk room exposure complete mode=" .. mode ..
    " matched=" .. tostring(matched) .. " added=" .. tostring(added) ..
    " exposed=" .. tostring(#exposed_rooms))
  log("bulk room exposure complete: mode=" .. mode .. " matched=" .. tostring(matched) ..
    " added=" .. tostring(added) .. " total=" .. tostring(#exposed_rooms))
  return true
end

function DPSBridgeRuntime.remove_exposed_room_action()
  local room = DPSBridgeRuntime.selected_exposure_room()
  if not room then log_error("Remove Exposed Room requires a valid Exposure Room selection") return end
  local previously_exposed = explicit_exposed_ids[room.id] == true
  explicit_exposed_ids[room.id] = nil
  if not persist_exposed_rooms() then
    explicit_exposed_ids[room.id] = previously_exposed and true or nil
    return false
  end
  DPSBridgeRuntime.refresh_exposure_runtime()
  DPSBridgeRuntime.log_standard("room exposure removed room=" .. room.name .. " id=" .. tostring(room.id))
  log("explicit room exposure removed: " .. room.name .. " [" .. tostring(room.id) .. "]")
  return true
end

function DPSBridgeRuntime.clear_exposed_rooms_action()
  if not property_enabled("Room Exposure Removal Armed", "Yes") then
    log("Remove all exposed rooms refused - not armed")
    return false
  end
  update_property("Room Exposure Removal Armed", "No")
  local previous = copy_exposed_room_ids()
  explicit_exposed_ids = {}
  if not persist_exposed_rooms() then
    explicit_exposed_ids = previous
    return false
  end
  DPSBridgeRuntime.refresh_exposure_runtime()
  DPSBridgeRuntime.log_standard("room exposures cleared")
  log("all explicit room exposures cleared")
  return true
end

function DPSBridgeRuntime.list_exposed_rooms_action()
  log("========== Explicit HA Room Exposure ==========")
  if #exposed_rooms == 0 then log("EXPOSED ROOM = None") end
  for _, room in ipairs(exposed_rooms) do log("EXPOSED ROOM = " .. room.name .. " [" .. tostring(room.id) .. "]") end
  log("===============================================")
end

function DPSBridgeRuntime.selected_assignment()
  local room = assignment_room_by_display[tostring(Properties["Assignment Room"] or "")]
  local source = assignment_source_by_display[tostring(Properties["Assignment Source"] or "")]
  local kind = string.lower(trim(Properties["Assignment Kind"] or ""))
  if not room then return nil, nil, nil, "valid Assignment Room required" end
  if not source then return nil, nil, nil, "valid known Assignment Source required" end
  if kind ~= "watch" and kind ~= "listen" then return nil, nil, nil, "Assignment Kind must be watch or listen" end
  if not source[kind] then return nil, nil, nil, "selected proxy is not classified as an eligible " .. kind .. " source" end
  return room, source, kind
end

function DPSBridgeRuntime.add_source_assignment_action()
  local room, source, kind, err = DPSBridgeRuntime.selected_assignment()
  if not room then log_error("Add Source Assignment: " .. err) return end
  local rows, key, found = DPSBridgeRuntime.source_assignment_rows(), tostring(room.id) .. "|" .. kind .. "|" .. tostring(source.device_id), false
  for _, row in ipairs(rows) do
    local room_id, row_kind, proxy_id = row:match("^%s*([^|]+)|([^|]+)|([^|]+)")
    if tonumber(room_id) == room.id and string.lower(trim(row_kind)) == kind and tonumber(proxy_id) == source.device_id then found = true end
  end
  if not found then rows[#rows + 1] = key .. "|" .. safe_source_label(source.name, "Source " .. tostring(source.device_id)) end
  DPSBridgeRuntime.set_room_source_rows(rows)
  log("manual source assignment " .. (found and "already present" or "added") .. ": room=" .. room.name ..
    " kind=" .. kind .. " proxy=" .. tostring(source.device_id) .. " (configuration only; no source command sent)")
end

function DPSBridgeRuntime.remove_source_assignment_action()
  local room, source, kind, err = DPSBridgeRuntime.selected_assignment()
  if not room then log_error("Remove Source Assignment: " .. err) return end
  local kept, removed = {}, 0
  for _, row in ipairs(DPSBridgeRuntime.source_assignment_rows()) do
    local room_id, row_kind, proxy_id = row:match("^%s*([^|]+)|([^|]+)|([^|]+)")
    if tonumber(room_id) == room.id and string.lower(trim(row_kind)) == kind and tonumber(proxy_id) == source.device_id then
      removed = removed + 1
    else kept[#kept + 1] = row end
  end
  DPSBridgeRuntime.set_room_source_rows(kept)
  log("manual source assignment removed=" .. tostring(removed) .. ": room=" .. room.name ..
    " kind=" .. kind .. " proxy=" .. tostring(source.device_id) .. " (configuration only; no source command sent)")
end

function DPSBridgeRuntime.list_source_assignments_action()
  log("========== Manual Per-room Source Assignments ==========")
  local rows = DPSBridgeRuntime.source_assignment_rows()
  if #rows == 0 then log("SOURCE ASSIGNMENT = None") end
  for _, row in ipairs(rows) do log("SOURCE ASSIGNMENT = " .. row) end
  log("========================================================")
end

function DPSBridgeRuntime.trace_source_decision()
  local selected = property_value("Diagnostic Source", "")
  local device_id = tonumber(selected) or tonumber(tostring(selected):match("%[(%d+)%]%s*$")) or
    tonumber((DPSBridgeRuntime.diagnostic_source_by_display or {})[selected])
  if not device_id or device_id <= 0 then
    log("SOURCE DECISION TRACE refused: select a discovered device/proxy in Diagnostic Source")
    return false
  end
  local providers = DPSBridgeRuntime.topology_providers or {}
  local provider_roles = DPSBridgeRuntime.topology_provider_roles or {}
  local decisions = DPSBridgeRuntime.source_decisions or {}
  local metadata = topology_devices[device_id] or (providers[device_id] and providers[device_id].metadata) or {}
  local function edge_list(edges, kind)
    local result = {}
    for _, edge in ipairs(edges or {}) do
      if edge.binding_type:find(kind, 1, true) then
        result[#result + 1] = tostring(edge.producer) .. ">" .. tostring(edge.consumer) ..
          " binding=" .. tostring(edge.binding_id) .. " type=" .. tostring(edge.binding_type) ..
          " name=" .. tostring(edge.binding_name)
      end
    end
    table.sort(result)
    return result
  end
  local function graph_count(edges, kind)
    local count = 0
    for _, edge in ipairs(edges or {}) do if edge.binding_type:find(kind, 1, true) then count = count + 1 end end
    return count
  end
  local function node_list(edges, kind, incoming)
    local result, seen = {}, {}
    for _, edge in ipairs(edges or {}) do
      if edge.binding_type:find(kind, 1, true) then
        local id = incoming and edge.producer or edge.consumer
        if not seen[id] then
          local node = topology_devices[id] or (providers[id] and providers[id].metadata) or {}
          local role = provider_roles[id] and provider_roles[id][kind]
          result[#result + 1] = {
            id = id, name = node.name or safe_device_name(id) or "unknown",
            role = node.proxy_type or "unknown",
            classification = role and role.classification or node.node_classification or "unknown"
          }
          seen[id] = true
        end
      end
    end
    table.sort(result, function(a, b) return tonumber(a.id) < tonumber(b.id) end)
    return result
  end
  local incoming_watch, outgoing_watch = edge_list(topology_reverse[device_id], "watch"), edge_list(topology_graph[device_id], "watch")
  local decision = decisions[device_id] and (decisions[device_id].watch or decisions[device_id].listen) or nil
  local signal_kind = decisions[device_id] and decisions[device_id].watch and "watch" or
    (decisions[device_id] and decisions[device_id].listen and "listen" or "watch")
  local classification, selectable, reason, confidence = "not_classified", false, "no production candidate decision", "none"
  local downstream_semantics, semantic_input_edges, semantic_output_edges = "unavailable", 0, 0
  local semantic_binding_types, semantic_binding_names, semantic_declared_outputs = {}, {}, 0
  local media_service_driver, provider_style_listen_input, room_route_present = false, false, false
  if decision then
    downstream_semantics, semantic_input_edges, semantic_output_edges,
      semantic_binding_types, semantic_binding_names, semantic_declared_outputs =
      DPSBridgeRuntime.downstream_binding_semantics(signal_kind, decision.classification_input)
    media_service_driver, provider_style_listen_input, room_route_present =
      DPSBridgeRuntime.provider_style_media_service_evidence(
        signal_kind, metadata.driver, decision.classification_input)
    classification, selectable, reason, confidence = DPSBridgeRuntime.classify_source(
      signal_kind, metadata.name, metadata.driver, metadata.proxy_type,
      decision.classification_input, "binding_topology")
  end
  local candidate_added = false
  for _, room in ipairs(discovered_rooms) do
    for _, source in ipairs((room.sources or {})[signal_kind] or {}) do
      if tonumber(source.device_id) == device_id and source.origin == "binding_topology" then candidate_added = true end
    end
  end
  log("SOURCE DECISION TRACE")
  log("device_id=" .. tostring(device_id))
  log("device_name=" .. tostring(metadata.name or safe_device_name(device_id) or "unknown"))
  log("driver=" .. tostring(metadata.driver or ""))
  log("project_device_present=" .. (topology_devices[device_id] and "yes" or "no"))
  log("binding_provider_present=" .. (providers[device_id] and "yes" or "no"))
  log("binding_consumer_present=" .. ((topology_reverse[device_id] and #topology_reverse[device_id] > 0) and "yes" or "no"))
  log("watch_graph_in=" .. tostring(graph_count(topology_reverse[device_id], "watch")))
  log("watch_graph_out=" .. tostring(graph_count(topology_graph[device_id], "watch")))
  log("listen_graph_in=" .. tostring(graph_count(topology_reverse[device_id], "listen")))
  log("listen_graph_out=" .. tostring(graph_count(topology_graph[device_id], "listen")))
  log("incoming_watch_edges=" .. json_encode(incoming_watch))
  log("outgoing_watch_edges=" .. json_encode(outgoing_watch))
  log("upstream_nodes=" .. json_encode(node_list(topology_reverse[device_id], signal_kind, true)))
  log("downstream_nodes=" .. json_encode(node_list(topology_graph[device_id], signal_kind, false)))
  log("rooms_reached=" .. json_encode(decision and decision.rooms_reached or {}))
  log("downstream_semantics.kind=" .. tostring(signal_kind))
  log("downstream_semantics.result=" .. tostring(downstream_semantics))
  log("downstream_semantics.receiver_input_only=" .. tostring(downstream_semantics == "receiver_input_only"))
  log("downstream_semantics.explicit_source_output=" .. tostring(semantic_output_edges > 0))
  log("downstream_semantics.declared_av_outputs=" .. tostring(semantic_declared_outputs))
  log("downstream_semantics.input_edge_count=" .. tostring(semantic_input_edges))
  log("downstream_semantics.output_edge_count=" .. tostring(semantic_output_edges))
  log("downstream_semantics.binding_types=" .. json_encode(semantic_binding_types))
  log("downstream_semantics.binding_names=" .. json_encode(semantic_binding_names))
  log("media_service_driver=" .. tostring(media_service_driver))
  log("provider_style_listen_input=" .. tostring(provider_style_listen_input))
  log("room_route_present=" .. tostring(room_route_present))
  log("dual_kind_receiver_service_child=" ..
    tostring(decision and decision.classification_input.dual_kind_receiver_service_child == true))
  log("watch_output_targets=" .. json_encode(decision and decision.classification_input.watch_output_targets or {}))
  log("listen_output_targets=" .. json_encode(decision and decision.classification_input.listen_output_targets or {}))
  log("same_receiver_target=" ..
    tostring(decision and decision.classification_input.same_receiver_target == true))
  log("upstream_watch_present=" ..
    tostring(decision and decision.classification_input.upstream_watch_present == true))
  log("upstream_listen_present=" ..
    tostring(decision and decision.classification_input.upstream_listen_present == true))
  log("classifier_inputs=" .. json_encode(decision and decision.classification_input or {}))
  log("classifier_branch_order=receiver_input_only_before_recognised_source_proxy_driver_capability")
  if reason == "recognised source proxy/driver capability" then
    log("classifier_first_matched_branch=recognised_source_proxy_driver_capability")
  elseif reason == "receiver-owned service child is not a standalone Watch source" then
    log("classifier_first_matched_branch=receiver_input_only")
  else
    log("classifier_first_matched_branch=reason:" .. tostring(reason))
  end
  log("classify_source_result=" .. tostring(classification) .. " reason=" .. tostring(reason))
  log("classification_confidence=" .. tostring(confidence))
  log("selectable=" .. tostring(selectable))
  log("candidate_added=" .. tostring(candidate_added))
  if not selectable or not candidate_added then
    log("EXACT_REJECTION_BRANCH=" .. tostring(decision and decision.rejection_branch or "no_production_candidate_decision"))
    log("EXACT_REJECTION_REASON=" .. tostring(decision and decision.rejection_reason or reason))
  end
  return true
end

function DPSBridgeRuntime.refresh_diagnostic_source_list(providers, graph, reverse)
  providers, graph, reverse = providers or {}, graph or {}, reverse or {}
  local values, devices = {}, {}
  local function remember(device_id, metadata)
    device_id = tonumber(device_id)
    if not device_id or device_id <= 0 or devices[device_id] then return end
    metadata = metadata or topology_devices[device_id] or
      (providers[device_id] and providers[device_id].metadata) or {}
    local name = metadata.name or safe_device_name(device_id) or ("Device " .. tostring(device_id))
    local display = sanitise_list_value(name, "Device " .. tostring(device_id)) .. " [" .. tostring(device_id) .. "]"
    devices[device_id] = display
    values[#values + 1] = display
  end
  -- This diagnostic catalogue deliberately precedes and bypasses source
  -- eligibility. It is the union of project records and every provider and
  -- consumer observed in the binding graph, including infrastructure/rejected
  -- nodes that never enter the effective source inventory.
  for device_id, metadata in pairs(topology_devices) do remember(device_id, metadata) end
  for device_id, provider in pairs(providers) do remember(device_id, provider.metadata) end
  for producer_id, edges in pairs(graph) do
    remember(producer_id)
    for _, edge in ipairs(edges or {}) do remember(edge.consumer) end
  end
  for consumer_id, edges in pairs(reverse) do
    remember(consumer_id)
    for _, edge in ipairs(edges or {}) do remember(edge.producer) end
  end
  table.sort(values, function(a, b) return string.lower(a) < string.lower(b) end)
  DPSBridgeRuntime.diagnostic_source_by_display = {}
  for device_id, display in pairs(devices) do
    DPSBridgeRuntime.diagnostic_source_by_display[display] = device_id
  end
  if #values == 0 then
    log("Diagnostic Source list not updated: topology/binding discovery returned no devices")
    return false
  end
  local ok, err = pcall(function()
    C4:UpdatePropertyList("Diagnostic Source", table.concat(values, ","))
  end)
  if not ok then
    log_error("Unable to populate Diagnostic Source: " .. tostring(err))
    return false
  end
  log("Diagnostic Source list updated: " .. tostring(#values) ..
    " project/binding-discovered providers and consumers")
  return true
end

function DPSBridgeRuntime.favourite_editor_item()
  local selected = tostring(property_value("Favourite Selection", ""))
  local key = DPSBridgeRuntime.favourite_by_display and DPSBridgeRuntime.favourite_by_display[selected] or
    DPSBridgeRuntime.current_favourite_editor_key
  for _, favourite in ipairs(global_favourites) do
    if key == DPSBridgeRuntime.favourite_key(favourite.provider, favourite.id) then return favourite end
  end
  return nil
end

function DPSBridgeRuntime.favourite_editor_input()
  local result = {
    name = trim(property_value("Favourite Name", "")),
    provider = trim(property_value("Favourite Provider", "")),
    id = trim(property_value("Favourite Provider ID", "")),
    subtitle = trim(property_value("Favourite Subtitle", "")),
    scope = "global", control_method = "composer_fallback", availability = "unrouted", rooms = {}
  }
  for _, value in ipairs({result.name, result.provider, result.id, result.subtitle}) do
    if value:find("[|;\r\n]") then return nil, "favourite fields cannot contain |, ;, or line breaks" end
  end
  if result.name == "" or result.provider == "" or result.id == "" then
    return nil, "Favourite Name, Provider and Provider ID are required"
  end
  result.favourite_id = result.id
  return result
end

function DPSBridgeRuntime.write_favourite_editor(items, status, preferred_key)
  updating_source_properties = true
  update_property("Favourites", DPSBridgeRuntime.serialise_favourites(items))
  updating_source_properties = false
  configure_favourites(preferred_key)
  log("Favourite editor result: " .. status)
end

function DPSBridgeRuntime.add_favourite_action()
  local item, err = DPSBridgeRuntime.favourite_editor_input()
  if not item then log_error(err) return false end
  local key = DPSBridgeRuntime.favourite_key(item.provider, item.id)
  for _, existing in ipairs(global_favourites) do
    if DPSBridgeRuntime.favourite_key(existing.provider, existing.id) == key then
      log_error("Favourite already exists; select it and use Update Favourite") return false
    end
  end
  local items = {}
  for _, existing in ipairs(DPSBridgeRuntime.manual_favourites) do items[#items + 1] = existing end
  items[#items + 1] = item
  DPSBridgeRuntime.write_favourite_editor(items, "Added " .. item.name .. " [" .. item.id .. "]", key)
  log("GLOBAL FAVOURITE ADDED provider=" .. item.provider .. " id=" .. item.id .. " name=" .. item.name)
  return true
end

function DPSBridgeRuntime.update_favourite_action()
  local selected = DPSBridgeRuntime.favourite_editor_item()
  if not selected then log_error("Select an existing Favourite before Update Favourite") return false end
  local replacement, err = DPSBridgeRuntime.favourite_editor_input()
  if not replacement then log_error(err) return false end
  local selected_key = DPSBridgeRuntime.favourite_key(selected.provider, selected.id)
  local replacement_key = DPSBridgeRuntime.favourite_key(replacement.provider, replacement.id)
  local items, replaced = {}, false
  for _, existing in ipairs(global_favourites) do
    local key = DPSBridgeRuntime.favourite_key(existing.provider, existing.id)
    if key == replacement_key and key ~= selected_key then
      log_error("Updated Provider/ID duplicates another favourite") return false
    end
  end
  for _, existing in ipairs(DPSBridgeRuntime.manual_favourites) do
    local key = DPSBridgeRuntime.favourite_key(existing.provider, existing.id)
    if key == selected_key then items[#items + 1], replaced = replacement, true
    else items[#items + 1] = existing end
  end
  if not replaced then items[#items + 1], replaced = replacement, true end
  DPSBridgeRuntime.write_favourite_editor(items, "Updated " .. replacement.name .. " [" .. replacement.id .. "]",
    replacement_key)
  log("GLOBAL FAVOURITE UPDATED provider=" .. replacement.provider .. " id=" .. replacement.id ..
    " name=" .. replacement.name)
  return true
end

function DPSBridgeRuntime.remove_favourite_action()
  local selected = DPSBridgeRuntime.favourite_editor_item()
  if not selected then log_error("Select an existing Favourite before Remove Favourite") return false end
  local selected_key = DPSBridgeRuntime.favourite_key(selected.provider, selected.id)
  local items, removed = {}, false
  for _, existing in ipairs(DPSBridgeRuntime.manual_favourites) do
    if DPSBridgeRuntime.favourite_key(existing.provider, existing.id) ~= selected_key then
      items[#items + 1] = existing
    else removed = true end
  end
  if not removed then log_error("Automatically discovered favourites cannot be removed; remove them in TuneIn My Favorites") return false end
  DPSBridgeRuntime.write_favourite_editor(items, "Removed " .. selected.name .. " [" .. selected.id .. "]",
    "__none__")
  log("GLOBAL FAVOURITE REMOVED provider=" .. selected.provider .. " id=" .. selected.id .. " name=" .. selected.name)
  return true
end

function DPSBridgeRuntime.list_favourites_action()
  log("GLOBAL FAVOURITES count=" .. tostring(#global_favourites))
  for _, favourite in ipairs(global_favourites) do
    log("GLOBAL FAVOURITE provider=" .. favourite.provider .. " id=" .. favourite.id ..
      " name=" .. favourite.name .. " subtitle=" .. tostring(favourite.subtitle or "") ..
      " rooms=" .. table.concat(favourite.rooms or {}, ",") ..
      " control_method=" .. tostring(favourite.control_method))
  end
  return true
end

function DPSBridgeRuntime.load_favourite_editor_selection()
  local display = tostring(property_value("Favourite Selection", ""))
  local key = DPSBridgeRuntime.favourite_by_display and DPSBridgeRuntime.favourite_by_display[display] or nil
  DPSBridgeRuntime.current_favourite_editor_key = key
  local selected = DPSBridgeRuntime.favourite_editor_item()
  if not selected then
    update_property("Favourite Name", "")
    update_property("Favourite Provider", "TuneIn")
    update_property("Favourite Provider ID", "")
    update_property("Favourite Subtitle", "")
    return false
  end
  update_property("Favourite Name", selected.name)
  update_property("Favourite Provider", selected.provider)
  update_property("Favourite Provider ID", selected.id)
  update_property("Favourite Subtitle", selected.subtitle or "")
  return true
end

function DPSBridgeRuntime.forget_site_discovery_state()
  if not property_enabled("Discovery Reset Armed", "Yes") then
    log("Discovery reset refused - not armed")
    return false
  end
  log("FORGET SITE DISCOVERY STATE - BEGIN")
  DPSBridgeRuntime.discovery_reset_in_progress = true
  local function row_count(value)
    local count = 0
    for _ in tostring(value or ""):gmatch("[^;\r\n]+") do count = count + 1 end
    return count
  end
  local learned_count = count_entries(learned_sources)
  local manual_count = row_count(property_value("Room Source IDs", ""))
  local legacy_count = row_count(property_value("Watch Sources", "")) + row_count(property_value("Listen Sources", ""))
  local topology_count = count_entries(topology_devices) + topology_edge_count
  local relationship_count = 0
  for _, room in ipairs(discovered_rooms) do
    relationship_count = relationship_count + #((room.sources or {}).watch or {}) + #((room.sources or {}).listen or {})
  end
  local provider_cache_count = count_entries(DPSBridgeRuntime.topology_providers) +
    count_entries(DPSBridgeRuntime.source_decisions) + count_entries(source_overrides)
  local legacy_favourite_ownership, normalised_favourites, normalised_favourite_seen = 0, {}, {}
  for row in tostring(property_value("Favourites", "")):gmatch("[^;\r\n]+") do
    local fields = {}
    for value in row:gmatch("[^|]+") do fields[#fields + 1] = trim(value) end
    local normalised_row = row
    if #fields >= 4 and string.lower(fields[1] or "") ~= "global" then
      legacy_favourite_ownership = legacy_favourite_ownership + 1
      normalised_row = fields[2] .. "|" .. fields[3] .. "|" .. fields[4]
    end
    if not normalised_favourite_seen[normalised_row] then
      normalised_favourite_seen[normalised_row] = true
      normalised_favourites[#normalised_favourites + 1] = normalised_row
    end
  end
  C4:PersistSetValue("LearnedSourcesV1", json_encode({schema_version = LEARNED_SOURCE_SCHEMA_VERSION, entries = {}}), false)
  for _, key in ipairs({
    "LearnedSourcesMalformedBackup", "LearnedSources", "LearnedSourceMappings",
    "SourceAssignmentsV1", "RoomSourceAssignmentsV1", "SourceDiscoveryV1", "SourceTopologyV1",
    "MigratedSourceStateV1", "LegacySourceState", "FavouriteRoomOwnershipV1",
    "LegacyPrimaryRoomV1", "DefaultRoomV1"
  }) do C4:PersistSetValue(key, "", false) end
  updating_source_properties = true
  update_property("Room Source IDs", "")
  update_property("Watch Sources", "")
  update_property("Listen Sources", "")
  update_property("Source Classification Overrides", "")
  if legacy_favourite_ownership > 0 then update_property("Favourites", table.concat(normalised_favourites, ";")) end
  update_property("Discovery Reset Armed", "No")
  updating_source_properties = false
  learned_sources, topology_sources, topology_devices, topology_graph, topology_reverse = {}, {}, {}, {}, {}
  physical_sources, source_overrides, online_media_services = {}, {}, {}
  assignment_source_by_display = {}
  DPSBridgeRuntime.topology_providers, DPSBridgeRuntime.topology_provider_roles = {}, {}
  DPSBridgeRuntime.source_decisions = {}
  log("learned assignments cleared = " .. tostring(learned_count))
  log("manual assignments cleared = " .. tostring(manual_count))
  log("legacy source rows cleared = " .. tostring(legacy_count))
  log("cached topology entries cleared = " .. tostring(topology_count))
  log("cached room/source relationships cleared = " .. tostring(relationship_count))
  log("legacy favourite ownership rows cleared = " .. tostring(legacy_favourite_ownership))
  log("provider/source cache cleared = " .. tostring(provider_cache_count))
  log("FORGET SITE DISCOVERY STATE - COMPLETE")
  log("fresh topology refresh starting")
  local ok = reload_room_configuration()
  DPSBridgeRuntime.discovery_reset_in_progress = false
  return ok
end

function ExecuteCommand(strCommand, tParams)
  log("ExecuteCommand received: " .. tostring(strCommand))
  tParams = tParams or {}
  if strCommand == "LUA_ACTION" and tParams.ACTION then strCommand = tParams.ACTION end
  protected("Composer action " .. tostring(strCommand), function()
    if strCommand == "START_BRIDGE" then start_server("Start Bridge action")
    elseif strCommand == "STOP_BRIDGE" then stop_server("Stop Bridge action", true)
    elseif strCommand == "TEST_LISTENER" then start_server("Test Listener action")
    elseif strCommand == "DUMP_DIAGNOSTICS" then DPSBridgeRuntime.dump_diagnostics()
    elseif strCommand == "LIST_ROOMS" then DPSBridgeRuntime.list_rooms()
    elseif strCommand == "REFRESH_SOURCE_TOPOLOGY" then reload_room_configuration()
    elseif strCommand == "ADD_EXPOSED_ROOM" then DPSBridgeRuntime.add_exposed_room_action()
    elseif strCommand == "REMOVE_EXPOSED_ROOM" then DPSBridgeRuntime.remove_exposed_room_action()
    elseif strCommand == "EXPOSE_ALL_ROOMS" then DPSBridgeRuntime.expose_rooms_action(false)
    elseif strCommand == "EXPOSE_ROOMS_WITH_MEDIA" then DPSBridgeRuntime.expose_rooms_action(true)
    elseif strCommand == "REMOVE_ALL_EXPOSED_ROOMS" then DPSBridgeRuntime.clear_exposed_rooms_action()
    elseif strCommand == "CLEAR_EXPOSED_ROOMS" then DPSBridgeRuntime.clear_exposed_rooms_action()
    elseif strCommand == "LIST_EXPOSED_ROOMS" then DPSBridgeRuntime.list_exposed_rooms_action()
    elseif strCommand == "ADD_SOURCE_ASSIGNMENT" then DPSBridgeRuntime.add_source_assignment_action()
    elseif strCommand == "REMOVE_SOURCE_ASSIGNMENT" then DPSBridgeRuntime.remove_source_assignment_action()
    elseif strCommand == "LIST_SOURCE_ASSIGNMENTS" then DPSBridgeRuntime.list_source_assignments_action()
    elseif strCommand == "TRACE_SOURCE_DECISION" then DPSBridgeRuntime.trace_source_decision()
    elseif strCommand == "FORGET_SITE_DISCOVERY_STATE" then DPSBridgeRuntime.forget_site_discovery_state()
    elseif strCommand == "ADD_FAVOURITE" then DPSBridgeRuntime.add_favourite_action()
    elseif strCommand == "UPDATE_FAVOURITE" then DPSBridgeRuntime.update_favourite_action()
    elseif strCommand == "REMOVE_FAVOURITE" then DPSBridgeRuntime.remove_favourite_action()
    elseif strCommand == "LIST_FAVOURITES" then DPSBridgeRuntime.list_favourites_action()
    else log("unknown command ignored: " .. tostring(strCommand)) end
  end)
end
