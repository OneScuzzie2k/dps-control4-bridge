-- Executable lifecycle regression harness for a Control4 Lua-compatible runtime.
-- Run from the repository root: lua tests/control4_fresh_install_harness.lua

local original_print = print
local persisted, pending_persisted, phase, runtime_logs, property_lists, property_attribs, server_payloads =
  {}, {}, "load", {}, {}, {}, {}
local uuid_calls, create_server_calls, room_discovery_calls, forbidden_updates = 0, 0, 0, 0
local sent_commands, device_variable_values, test_time_ms = {}, {}, 100000
local driver_variables, fired_events, favourite_timers = {}, {}, {}
local send_to_device_error = false
local get_devices_calls, empty_filter_returns_no_devices = {}, false
local media_context = 0
local broadcast_audio_by_context = {
  [849] = {[13247806] = "s77960", [13247807] = "s198663", [12926302] = "s20277", [13247808] = "s159773"}
}
local broadcast_audio_info = {
  [13247806] = {location = "s77960", name = "KISSTORY"},
  [13247807] = {location = "s198663", name = "KISS XTRA"},
  [12926302] = {location = "s20277", name = "BBC Radio 1Xtra"},
  [13247808] = {location = "s159773", name = "Today's R&B - Urbanradio.com"}
}

Properties = {
  ["API Token"] = "", ["Bridge Enabled"] = "On", ["Listening Port"] = "8240",
  ["Allowed Client IPv4/CIDR"] = "", ["Diagnostic Level"] = "Verbose",
  ["Diagnostic Source"] = "", ["Discovery Reset Armed"] = "No",
  ["Room Exposure Removal Armed"] = "No",
  ["Room Source IDs"] = "", ["Watch Sources"] = "", ["Listen Sources"] = "",
  ["Favourites"] = "BBC Radio 1Xtra|TuneIn|s20277", ["Source Classification Overrides"] = "",
  ["Favourite Selection"] = "", ["Favourite Name"] = "", ["Favourite Provider"] = "TuneIn",
  ["Favourite Provider ID"] = "", ["Favourite Subtitle"] = ""
}

local function timer(callback)
  local item = {callback = callback, cancelled = false}
  function item:Cancel() self.cancelled = true end
  return item
end

C4 = {}
function C4:AllowExecute() end
function C4:DebugLog(message) runtime_logs[#runtime_logs + 1] = tostring(message) end
function C4:ErrorLog() end
function C4:AddVariable() end
function C4:SetVariable(name, value) driver_variables[name] = value end
function C4:UpdateProperty(name, value)
  if phase == "init" then forbidden_updates = forbidden_updates + 1 end
  Properties[name] = value
end
function C4:UpdatePropertyList(name, values, default_value)
  property_lists[name] = values
  if default_value ~= nil then Properties[name] = default_value end
end
function C4:SetPropertyAttribs(name, value)
  assert(phase ~= "init", "SetPropertyAttribs must not run during OnDriverInit")
  property_attribs[name] = value
end
function C4:UUID(kind)
  assert(kind == "RANDOM")
  uuid_calls = uuid_calls + 1
  return uuid_calls % 2 == 1 and "11111111-1111-4111-8111-111111111111" or
    "22222222-2222-4222-8222-222222222222"
end
function C4:PersistGetValue(name, encrypted)
  if name == "ApiTokenV1" then assert(encrypted == true) end
  return persisted[name]
end
function C4:PersistSetValue(name, value, encrypted)
  if name == "ApiTokenV1" then assert(encrypted == true) end
  if name == "ExplicitExposedRoomsV1" then pending_persisted[name] = value
  else persisted[name] = value end
end
function C4:CreateServer(port)
  create_server_calls = create_server_calls + 1
  OnServerStatusChanged(port, "ONLINE")
end
function C4:DestroyServer() end
function C4:GetDevicesByC4iName(name)
  assert(name == "roomdevice.c4i")
  room_discovery_calls = room_discovery_calls + 1
  return {
    [1063] = "Garage", [9] = "Lounge", [101] = "Dining Room", [102] = "Equipment Room",
    [103] = "Kitchen", [104] = "Master Bedroom", [105] = "Tulisa Bedroom", [106] = "Cinema",
    [107] = "Study", [108] = "Guest Bedroom", [109] = "Utility", [110] = "Garden",
    [111] = "Hall", [112] = "Landing", [113] = "Office"
  }
end
local device_names = {
  [1063] = "Garage", [1492] = "Guide Helper A", [1547] = "Guide Helper B",
  [2393] = "Source Device A", [1489] = "Source Device B", [2717] = "HDMI Matrix",
  [2219] = "Garage AV Receiver", [2579] = "Apple TV", [2659] = "PlayStation",
  [2186] = "Xbox", [2575] = "Shared Apple TV", [2223] = "Receiver Service Child",
  [849] = "TuneIn", [2222] = "Garage TuneIn Service",
  [2231] = "Receiver Service A", [2229] = "Receiver Service B",
  [2230] = "Receiver Service C", [2233] = "Receiver Service D"
}
function C4:GetDeviceDisplayName(id) return device_names[id] or ("Device " .. tostring(id)) end
function C4:GetDevices(filter)
  get_devices_calls[#get_devices_calls + 1] = filter == nil and "omitted" or "table"
  if empty_filter_returns_no_devices and filter ~= nil then return {} end
  local result = {}
  for id, name in pairs(device_names) do
    if id ~= 1063 then
      local driver = (id == 2393 or id == 1489) and "satellite.c4i" or
        id == 849 and "media_service.c4i" or
        (id == 2579 or id == 2575 or id == 2223 or id == 2231 or id == 2229 or
          id == 2230 or id == 2233) and "media_player.c4i" or
        id == 2219 and "receiver.c4i" or id == 2717 and "matrix.c4i" or "source.c4i"
      local proxy_type = (id == 1492 or id == 1547) and "MediaService" or
        ((id == 2393 or id == 1489 or id == 2219) and "Receiver" or "AVProxy")
      result[id] = {deviceId = id, name = name, c4iName = driver, proxyType = proxy_type,
        roomId = id == 2219 and 1063 or nil}
    end
  end
  return result
end
local input_bindings = {
  [2393] = {
    {bindingid = 2000, provider = true, name = "Source video output"},
    {bindingid = 1000, consumer = true, name = "Content input"}
  },
  [1489] = {
    {bindingid = 2000, provider = true, name = "Source video output"},
    {bindingid = 1000, consumer = true, name = "Content input"}
  },
  [2579] = {{bindingid = 2000, provider = true, name = "Source video output"}},
  [2223] = {{bindingid = 2035, provider = true, name = "Declared output capability"}},
  [849] = {{bindingid = 4849, provider = true, name = "TuneIn Listen output"}},
  [2222] = {{bindingid = 4222, provider = true, name = "TuneIn receiver Listen output"}},
  [2231] = {
    {bindingid = 2031, provider = true, name = "Service Watch output"},
    {bindingid = 4031, provider = true, name = "Service Listen output"}
  },
  [2229] = {
    {bindingid = 2029, provider = true, name = "Service Watch output"},
    {bindingid = 4029, provider = true, name = "Service Listen output"}
  },
  [2230] = {
    {bindingid = 2030, provider = true, name = "Service Watch output"},
    {bindingid = 4030, provider = true, name = "Service Listen output"}
  },
  [2233] = {
    {bindingid = 2033, provider = true, name = "Service Watch output"},
    {bindingid = 4033, provider = true, name = "Service Listen output"}
  },
  [2717] = {{bindingid = 1001, consumer = true, name = "Routing input"}},
  [2219] = {
    {bindingid = 1001, consumer = true}, {bindingid = 1002, consumer = true},
    {bindingid = 1003, consumer = true}, {bindingid = 1004, consumer = true},
    {bindingid = 1005, consumer = true},
    {bindingid = 1018, consumer = true, name = "Receiver service input"},
    {bindingid = 3018, consumer = true, name = "Receiver Listen service input"},
    {bindingid = 3022, consumer = true, name = "TuneIn receiver input"}
  }
}
local input_providers = {
  ["2393|1000"] = 1492, ["1489|1000"] = 1547, ["2717|1001"] = 1489,
  ["2219|1001"] = 2393, ["2219|1002"] = 2717,
  ["2219|1004"] = 2659, ["2219|1005"] = 2186,
  ["2219|1018"] = 2223, ["2219|3018"] = 2223, ["2219|3022"] = 2222
}
local output_consumers = {
  ["2393|2000"] = {[2219] = "Garage Receiver"},
  ["1489|2000"] = {[2717] = "Video transport"},
  ["2579|2000"] = {[2219] = "Garage Receiver"},
  ["849|4849"] = {[2222] = "Garage TuneIn Service"},
  ["2222|4222"] = {[2219] = "Garage Receiver"},
  ["2231|2031"] = {[2219] = "Garage Receiver"},
  ["2231|4031"] = {[2219] = "Garage Receiver"},
  ["2229|2029"] = {[2219] = "Garage Receiver"},
  ["2229|4029"] = {[2219] = "Garage Receiver"},
  ["2230|2030"] = {[2219] = "Garage Receiver"},
  ["2230|4030"] = {[2219] = "Garage Receiver"},
  ["2233|2033"] = {[2219] = "Garage Receiver"},
  ["2233|4033"] = {[2219] = "Garage Receiver"}
}
function C4:GetBindingsByDevice(id) return input_bindings[id] or {} end
function C4:GetBoundProviderDevice(id, binding_id) return input_providers[tostring(id) .. "|" .. tostring(binding_id)] end
function C4:GetBoundConsumerDevices(id, binding_id) return output_consumers[tostring(id) .. "|" .. tostring(binding_id)] or {} end
function C4:GetDeviceVariables() return {} end
function C4:GetVariable() return nil end
function C4:GetDeviceVariable(device_id, variable_id)
  return device_variable_values[tostring(device_id) .. "|" .. tostring(variable_id)]
end
function C4:MediaGetDeviceContext() return media_context end
function C4:MediaSetDeviceContext(device_id) media_context = tonumber(device_id) or 0 end
function C4:MediaGetAllBroadcastAudio() return broadcast_audio_by_context[media_context] or {} end
function C4:MediaGetBroadcastAudioInfo(media_id) return broadcast_audio_info[tonumber(media_id)] end
function C4:GetTime() test_time_ms = test_time_ms + 3 return test_time_ms end
function C4:SendToDevice(device_id, command, params)
  if send_to_device_error then error("fixture SendToDevice failure") end
  sent_commands[#sent_commands + 1] = {device_id = device_id, command = command, params = params}
end
function C4:RegisterVariableListener() end
function C4:UnregisterAllVariableListeners() end
function C4:SetTimer(delay, callback)
  local item = timer(callback)
  if delay == 10000 then favourite_timers[#favourite_timers + 1] = item end
  if delay == 3000 and callback then callback() end
  return item
end
function C4:ServerSend(handle, value) server_payloads[handle] = (server_payloads[handle] or "") .. tostring(value) end
function C4:ServerCloseClient() end
function C4:JsonEncode(value)
  if type(value) == "table" and value.accepted == true and value.dispatch_method then
    return "FAVOURITE_RESPONSE:" .. tostring(value.dispatch_method) .. ":" ..
      tostring(value.favourite_id or "")
  end
  if type(value) == "table" and value.error then return "ERROR:" .. tostring(value.error) end
  if type(value) == "table" and value.scope == "global" and type(value.favourites) == "table" then
    local records = {}
    for _, favourite in ipairs(value.favourites) do
      records[#records + 1] = table.concat({tostring(favourite.name), tostring(favourite.favourite_id),
        tostring(favourite.control4_media_id or ""), tostring(favourite.origin or "")}, "|")
    end
    return "FAVOURITES:" .. table.concat(records, ";")
  end
  if type(value) == "table" and type(value.rooms) == "table" then
    local names = {}
    for _, room in ipairs(value.rooms) do names[#names + 1] = tostring(room.name or room.room_name or "unknown") end
    return "ROOMS:" .. tostring(#value.rooms) .. ":" .. table.concat(names, ",")
  end
  if type(value) == "table" and value.schema_version == 1 and type(value.room_ids) == "table" then
    return "EXPOSURE:" .. table.concat(value.room_ids, ",")
  end
  return "{}"
end
function C4:JsonDecode(value)
  if value == "FAVOURITE_S20277" then return {favourite_id = "s20277"} end
  if value == "FAVOURITE_S77960" then return {favourite_id = "s77960"} end
  if value == "FAVOURITE_S198663" then return {favourite_id = "s198663"} end
  if value == "FAVOURITE_S159773" then return {favourite_id = "s159773"} end
  if value == "FAVOURITE_MANUAL" then return {favourite_id = "manual-station"} end
  if value == "EXPOSURE_SENTINEL" then return {schema_version = 1, room_ids = {1063}} end
  local encoded_rooms = tostring(value or ""):match("^EXPOSURE:(.*)$")
  if encoded_rooms then
    local room_ids = {}
    for room_id in encoded_rooms:gmatch("%d+") do room_ids[#room_ids + 1] = tonumber(room_id) end
    return {schema_version = 1, room_ids = room_ids}
  end
  return {}
end
function C4:FireEventByID(event_id)
  local snapshot = {}
  for name, value in pairs(driver_variables) do snapshot[name] = value end
  fired_events[#fired_events + 1] = {event_id = event_id, variables = snapshot}
end

local function commit_persistence()
  for name, value in pairs(pending_persisted) do persisted[name] = value end
  pending_persisted = {}
end

local function api_request(method, path, body, handle)
  handle = handle or 9000
  body = body or ""
  server_payloads[handle] = ""
  OnServerConnectionStatusChanged(handle, 8240, "ONLINE", "192.0.2.20")
  OnServerDataIn(handle, tostring(method) .. " " .. path .. " HTTP/1.1\r\nAuthorization: Bearer " ..
    tostring(Properties["API Token"]) .. "\r\nContent-Length: " .. tostring(#body) .. "\r\n\r\n" .. body,
    "192.0.2.20", 50000)
  return server_payloads[handle] or ""
end

local function api_get(path, handle) return api_request("GET", path, "", handle) end

local function log_contains(value)
  for _, line in ipairs(runtime_logs) do if line:find(value, 1, true) then return true end end
  return false
end

local function log_count(value)
  local count = 0
  for _, line in ipairs(runtime_logs) do if line:find(value, 1, true) then count = count + 1 end end
  return count
end

local function load_and_start()
  phase = "load"
  dofile("control4/driver.lua")
  local helper_class, helper_eligible = DPSBridgeRuntime.classify_source(
    "watch", "Channel Catalogue", "source-family-driver", "MediaService",
    {device_id = 501, graph_out = 1}, "binding_topology")
  assert(helper_class == "media_service" and helper_eligible == false,
    "Watch media-service helper was exposed as a source")
  local source_class, source_eligible = DPSBridgeRuntime.classify_source(
    "watch", "Source Proxy", "", "AVProxy",
    {device_id = 502, graph_in = 1, graph_out = 1, av_outputs = 1, upstream_media_helper = true},
    "binding_topology")
  assert(source_class == "physical_source" and source_eligible == true,
    "downstream selectable source identity was not retained")
  local satellite_class, satellite_eligible = DPSBridgeRuntime.classify_source(
    "watch", "Satellite Source", "satellite.c4i", "Receiver",
    {device_id = 503, graph_in = 1, graph_out = 1, av_outputs = 1,
      binding_context = "Cable In Sky Network Video",
      downstream_edges = {{binding_type = "watch_output", discovery_direction = "output"}}},
    "binding_topology")
  assert(satellite_class == "physical_source" and satellite_eligible == true,
    "satellite.c4i capability did not precede receiver/intermediate fallback")
  local receiver_class, receiver_eligible = DPSBridgeRuntime.classify_source(
    "watch", "Garage AV Receiver", "receiver.c4i", "Receiver",
    {device_id = 504, graph_in = 4, graph_out = 1, av_outputs = 1,
      binding_context = "Cable Satellite HDMI inputs"}, "binding_topology")
  assert(receiver_class == "receiver_service" and receiver_eligible == false,
    "receiver input labels incorrectly promoted receiver infrastructure")
  local transport_class, transport_eligible = DPSBridgeRuntime.classify_source(
    "watch", "Video Matrix", "matrix.c4i", "AVSwitch",
    {device_id = 505, graph_in = 4, graph_out = 4}, "binding_topology")
  assert(transport_class == "infrastructure" and transport_eligible == false,
    "transport node was promoted as a source")
  local extender_class, extender_eligible = DPSBridgeRuntime.classify_source(
    "watch", "HDMI Extender", "hdmi_extender.c4i", "AVProxy",
    {device_id = 507, graph_in = 1, graph_out = 1}, "binding_topology")
  assert(extender_class == "infrastructure" and extender_eligible == false,
    "HDMI extender was promoted as a source")
  local apple_class, apple_eligible = DPSBridgeRuntime.classify_source(
    "watch", "Apple TV", "media_player.c4i", "AVProxy",
    {device_id = 506, graph_in = 0, graph_out = 1,
      downstream_edges = {{binding_type = "watch_output", discovery_direction = "output"}}},
    "binding_topology")
  assert(apple_class == "physical_source" and apple_eligible == true,
    "working media-player source classification regressed")
  local fire_tv_class, fire_tv_eligible = DPSBridgeRuntime.classify_source(
    "watch", "Fire TV", "media_player.c4i", "AVProxy",
    {device_id = 508, graph_out = 1,
      downstream_edges = {{binding_type = "watch_output", discovery_direction = "output"}}},
    "binding_topology")
  assert(fire_tv_class == "physical_source" and fire_tv_eligible == true,
    "standalone Fire TV source classification regressed")
  local amazon_class, amazon_eligible, amazon_reason = DPSBridgeRuntime.classify_source(
    "listen", "Provider Proxy", "media_service.c4i", "",
    {device_id = 700, graph_out = 1, room_route_present = true,
      binding_context = "Digital Audio Client",
      downstream_edges = {{binding_type = "listen_input", discovery_direction = "input"}}},
    "binding_topology")
  assert(amazon_class == "media_service" and amazon_eligible == true and
    amazon_reason == "provider-style media service relationship",
    "routed provider-style media service was rejected as infrastructure")
  local add_music_class, add_music_eligible = DPSBridgeRuntime.classify_source(
    "listen", "Configuration Helper", "media_service.c4i", "",
    {device_id = 701, graph_out = 1, room_route_present = true,
      binding_context = "Digital Audio Client",
      downstream_edges = {{binding_type = "listen_output", discovery_direction = "output"}}},
    "binding_topology")
  assert(add_music_class == "infrastructure" and add_music_eligible == false,
    "listen_output media-service configuration helper became selectable")
  local sonos_network_class, sonos_network_eligible = DPSBridgeRuntime.classify_source(
    "listen", "Audio Distribution Network", "avswitch.c4i", "AVSwitch",
    {device_id = 702, graph_out = 1, room_route_present = true,
      downstream_edges = {{binding_type = "listen_input", discovery_direction = "input"}}},
    "binding_topology")
  assert(sonos_network_class == "infrastructure" and sonos_network_eligible == false,
    "audio network infrastructure became selectable")
  local sonos_service_class, sonos_service_eligible = DPSBridgeRuntime.classify_source(
    "listen", "Audio Service", "media_service.c4i", "",
    {device_id = 703, graph_out = 1, room_route_present = true,
      downstream_edges = {{binding_type = "listen_output", discovery_direction = "output"}}},
    "binding_topology")
  assert(sonos_service_class == "media_service" and sonos_service_eligible == true,
    "existing non-infrastructure media-service classification regressed")
  local tunein_class, tunein_eligible, tunein_reason = DPSBridgeRuntime.classify_source(
    "listen", "TuneIn", "media_service.c4i", "",
    {device_id = 704, graph_out = 1, room_route_present = true,
      downstream_edges = {{binding_type = "listen_input", discovery_direction = "input"}}},
    "binding_topology")
  assert(tunein_class == "media_service" and tunein_eligible == true and
    tunein_reason == "TuneIn media-service proxy/bindings",
    "TuneIn classification path changed")
  for index, service_name in ipairs({"Spotify", "Bluetooth", "AirPlay", "NET", "USB"}) do
    local child_metadata = {
      device_id = 600 + index, graph_in = 1, graph_out = 1, declared_av_outputs = 2,
      downstream_edges = {
        {binding_type = "watch_input", discovery_direction = "input"},
        {binding_type = "listen_input", discovery_direction = "input"}
      }
    }
    local watch_class, watch_eligible = DPSBridgeRuntime.classify_source(
      "watch", service_name, "media_player.c4i", "AVProxy", child_metadata, "binding_topology")
    assert(watch_class == "receiver_service" and watch_eligible == false,
      "receiver-owned child leaked into Watch: " .. service_name)
    local listen_class, listen_eligible = DPSBridgeRuntime.classify_source(
      "listen", service_name, "media_player.c4i", "AVProxy", child_metadata, "binding_topology")
    assert(listen_class == "logical_source" and listen_eligible == true,
      "receiver-owned child was removed from Listen: " .. service_name)
    local semantics, input_count, output_count, binding_types, binding_names, declared_outputs =
      DPSBridgeRuntime.downstream_binding_semantics("watch", child_metadata)
    assert(semantics == "receiver_input_only" and input_count == 1 and output_count == 0 and declared_outputs == 2,
      "receiver child downstream semantics were not observable")
    assert(binding_types[1] == "watch_input" and binding_names[1] == "",
      "receiver child binding trace fields were incorrect")
  end
  local fallback_semantics = DPSBridgeRuntime.downstream_binding_semantics(
    "watch", {declared_av_outputs = 1, downstream_edges = {}})
  assert(fallback_semantics == "source_output_fallback",
    "declared AV output fallback was not retained for missing binding evidence")
  local mixed_semantics = DPSBridgeRuntime.downstream_binding_semantics("watch", {
    declared_av_outputs = 1,
    downstream_edges = {
      {binding_type = "watch_input", discovery_direction = "input"},
      {binding_type = "watch_output", discovery_direction = "output"}
    }
  })
  assert(mixed_semantics == "source_output",
    "explicit output did not win deterministic mixed binding evidence")
  local merged_input_semantics = DPSBridgeRuntime.downstream_binding_semantics("watch", {
    declared_av_outputs = 1,
    downstream_edges = {{
      binding_type = "watch_input", discovery_direction = "input",
      observed_directions = {input = true, output = true}
    }}
  })
  assert(merged_input_semantics == "receiver_input_only",
    "discovery direction redefined semantic watch_input as source output")
  local merged_output_semantics = DPSBridgeRuntime.downstream_binding_semantics("watch", {
    declared_av_outputs = 1,
    downstream_edges = {{
      binding_type = "watch_output", discovery_direction = "output",
      observed_directions = {input = true, output = true}
    }}
  })
  assert(merged_output_semantics == "source_output",
    "discovery direction redefined semantic watch_output as receiver input")
  local merged_listen_input = DPSBridgeRuntime.downstream_binding_semantics("listen", {
    declared_av_outputs = 1,
    downstream_edges = {{
      binding_type = "listen_input", discovery_direction = "input",
      observed_directions = {input = true, output = true}
    }}
  })
  assert(merged_listen_input == "receiver_input_only",
    "discovery direction redefined semantic listen_input as source output")
  local merged_listen_output = DPSBridgeRuntime.downstream_binding_semantics("listen", {
    downstream_edges = {{
      binding_type = "listen_output", discovery_direction = "output",
      observed_directions = {input = true, output = true}
    }}
  })
  assert(merged_listen_output == "source_output",
    "discovery direction redefined semantic listen_output as receiver input")
  local tunein_class, tunein_eligible = DPSBridgeRuntime.classify_source(
    "listen", "TuneIn", "media_service.c4i", "MediaService",
    {device_id = 700, graph_out = 1}, "binding_topology")
  assert(tunein_class == "media_service" and tunein_eligible == true,
    "TuneIn media-service handling regressed")
  phase = "init"
  OnDriverInit("LUA_INIT")
  phase = "late"
  OnDriverLateInit("LUA_INIT")
  phase = "running"
  local same_target = DPSBridgeRuntime.dual_kind_receiver_service_evidence(9001, {
    [9001] = {
      {producer = 9001, consumer = 2219, binding_type = "watch_output"},
      {producer = 9001, consumer = 2219, binding_type = "listen_output"}
    }
  }, {}, {driver = "media_player.c4i", proxy_type = "AVProxy"})
  assert(same_target.dual_kind_receiver_service_child == true and same_target.same_receiver_target == true,
    "same-receiver dual-kind service evidence was not detected")
  local different_targets = DPSBridgeRuntime.dual_kind_receiver_service_evidence(9002, {
    [9002] = {
      {producer = 9002, consumer = 2219, binding_type = "watch_output"},
      {producer = 9002, consumer = 2717, binding_type = "listen_output"}
    }
  }, {}, {driver = "media_player.c4i", proxy_type = "AVProxy"})
  assert(different_targets.dual_kind_receiver_service_child == false and
    different_targets.same_receiver_target == false,
    "dual outputs to different destinations were treated as a receiver service child")
  local watch_only = DPSBridgeRuntime.dual_kind_receiver_service_evidence(9003, {
    [9003] = {{producer = 9003, consumer = 2219, binding_type = "watch_output"}}
  }, {}, {driver = "media_player.c4i", proxy_type = "AVProxy"})
  assert(watch_only.dual_kind_receiver_service_child == false,
    "standalone Watch-only output was treated as a receiver service child")
end

print = function() end
load_and_start()
local fresh_token = Properties["API Token"]
assert(forbidden_updates == 0, "C4:UpdateProperty was invoked during OnDriverInit")
assert(type(fresh_token) == "string" and #fresh_token == 64, "fresh token was not generated")
assert(persisted.ApiTokenV1 == fresh_token, "fresh token was not persisted")
assert(uuid_calls == 2, "fresh token must use exactly two random UUIDs")
assert(create_server_calls == 1 and room_discovery_calls == 1, "listener/discovery did not start")
assert(Properties["Exposed Rooms"] == "None", "empty exposure must remain valid")
assert(Properties["Control4 Rooms Discovered"] == "15" and Properties["Control4 Rooms Scanned"] == "15",
  "whole-home 15-room discovery/scanning regressed")
for _, expected in ipairs({
    "BBC Radio 1Xtra [TuneIn / s20277]", "KISSTORY [TuneIn / s77960]",
    "KISS XTRA [TuneIn / s198663]", "Today's R&B - Urbanradio.com [TuneIn / s159773]"
  }) do
  assert(tostring(property_lists["Favourite Selection"]):find(expected, 1, true),
    "automatic TuneIn inventory omitted " .. expected)
end
assert(tostring(Properties["Favourite Mapping Status"]):find("4 global favourites (4 discovered, 1 manual before merge)", 1, true),
  "manual s20277 and discovered s20277 did not merge into one effective favourite")
assert(Properties["Favourites"] == "BBC Radio 1Xtra|TuneIn|s20277",
  "automatic TuneIn records leaked into persistent manual Favourites")
local automatic_api = api_get("/api/favourites", 9040)
for _, marker in ipairs({"BBC Radio 1Xtra|s20277|12926302|manual+control4_media_database",
    "KISSTORY|s77960|13247806|control4_media_database",
    "KISS XTRA|s198663|13247807|control4_media_database",
    "Today's R&B - Urbanradio.com|s159773|13247808|control4_media_database"}) do
  assert(automatic_api:find(marker, 1, true), "automatic favourite API omitted " .. marker)
end

Properties["Diagnostic Level"] = "Normal"
OnPropertyChanged("Diagnostic Level")

for _, property_name in ipairs({
    "Selected Room ID", "Rooms Scanned", "Graph Nodes", "Room/Watch Assignments",
    "Room Exposure", "Additional Room IDs", "Room Source IDs", "Watch Sources", "Listen Sources"
  }) do
  assert(property_attribs[property_name] == 1, "normal Composer UI did not hide " .. property_name)
end
for _, property_name in ipairs({
    "Driver Version", "Bridge Enabled", "Listening Port", "API Token", "Exposure Room", "Room Exposure Removal Armed",
    "Exposed Rooms", "Diagnostic Level", "Bridge Status", "Last Error", "Room Discovery Status",
    "Discovered Rooms", "Source Resolution Status", "Last Source Refresh", "TuneIn Discovery Status",
    "Favourite Mapping Status"
  }) do
  assert(property_attribs[property_name] ~= 1, "normal Composer UI hid required property " .. property_name)
end
assert(property_attribs["Diagnostic Source"] == 1 and property_attribs["Assignment Room"] == 1,
  "advanced properties cluttered normal Composer UI")
Properties["Diagnostic Level"] = "Verbose"
OnPropertyChanged("Diagnostic Level")
assert(property_attribs["Diagnostic Source"] == 0 and property_attribs["Discovery Reset Armed"] == 0 and
  property_attribs["Assignment Room"] == 0 and property_attribs["Source Classification Overrides"] == 0,
  "Verbose diagnostics did not reveal advanced properties")
assert(log_contains("SOURCE CANDIDATE ACCEPTED room=Garage kind=watch proxy=2393"),
  "first downstream selectable boundary was rejected")
assert(log_contains("SOURCE CANDIDATE ACCEPTED room=Garage kind=watch proxy=1489"),
  "routed downstream selectable boundary was rejected")
assert(not log_contains("SOURCE CANDIDATE ACCEPTED room=Garage kind=watch proxy=1547"),
  "media helper was exposed as a Watch source")
assert(not log_contains("SOURCE CANDIDATE ACCEPTED room=Garage kind=watch proxy=2717"),
  "routing intermediate was exposed as a Watch source")
assert(not log_contains("SOURCE CANDIDATE ACCEPTED room=Garage kind=watch proxy=2223"),
  "receiver input-only service child was exposed as a Watch source")
assert(log_contains("SOURCE CANDIDATE ACCEPTED room=Garage kind=listen proxy=2223"),
  "receiver service child did not remain a routed Listen source")
assert(log_contains("SOURCE CANDIDATE ACCEPTED room=Garage kind=listen proxy=849"),
  "TuneIn service proxy 849 did not retain its Garage Listen route")
for _, id in ipairs({2231, 2229, 2230, 2233}) do
  assert(not log_contains("SOURCE CANDIDATE ACCEPTED room=Garage kind=watch proxy=" .. tostring(id)),
    "dual-kind receiver service child leaked into Watch: " .. tostring(id))
  assert(log_contains("SOURCE CANDIDATE ACCEPTED room=Garage kind=listen proxy=" .. tostring(id)),
    "dual-kind receiver service child was removed from Listen: " .. tostring(id))
end
for _, id in ipairs({2579, 2659, 2186}) do
  assert(log_contains("SOURCE CANDIDATE ACCEPTED room=Garage kind=watch proxy=" .. tostring(id)),
    "working simple source was rejected: " .. tostring(id))
end
assert(log_count("SOURCE CANDIDATE ACCEPTED room=Garage kind=watch proxy=") == 5,
  "Garage Watch inventory was not exactly five physical sources")
for _, id in ipairs({2393, 1489, 2579, 1492, 1547, 2717, 2219}) do
  assert(tostring(property_lists["Diagnostic Source"]):find("[" .. tostring(id) .. "]", 1, true),
    "diagnostic selector omitted binding provider/consumer: " .. tostring(id))
end

-- Exact live v0.9.2 failure model: this controller returned an empty table for
-- the documented empty-filter form while still supporting the optional omitted
-- filter. The fallback must recover the same generic whole-project inventory.
empty_filter_returns_no_devices, get_devices_calls = true, {}
ExecuteCommand("REFRESH_SOURCE_TOPOLOGY", {})
assert(get_devices_calls[1] == "table" and get_devices_calls[2] == "omitted",
  "zero-device empty-filter result did not invoke the optional-filter fallback")
assert(Properties["Control4 Rooms Scanned"] == "15",
  "optional-filter fallback did not restore whole-home scanning")
assert(log_contains("device enumeration=omitted_filter_fallback"),
  "source refresh diagnostics did not identify the fallback enumeration method")
empty_filter_returns_no_devices = false

-- Discovered inventory is rebuilt rather than persisted: removing one media
-- database record removes only that candidate and retains manual configuration.
broadcast_audio_by_context[849][13247806] = nil
ExecuteCommand("REFRESH_SOURCE_TOPOLOGY", {})
assert(not tostring(property_lists["Favourite Selection"]):find("KISSTORY [TuneIn / s77960]", 1, true),
  "removed TuneIn database record survived automatic inventory refresh")
assert(Properties["Favourites"] == "BBC Radio 1Xtra|TuneIn|s20277",
  "automatic inventory refresh changed persistent manual favourites")
broadcast_audio_by_context[849][13247806] = "s77960"
ExecuteCommand("REFRESH_SOURCE_TOPOLOGY", {})
assert(tostring(property_lists["Favourite Selection"]):find("KISSTORY [TuneIn / s77960]", 1, true),
  "restored TuneIn database record did not return after refresh")

-- Explicit exposure begins empty, changes only through the selected-room
-- action. PersistGet deliberately remains stale until commit_persistence(),
-- matching the asynchronous DriverWorks persistence contract.
assert(api_get("/api/rooms", 9001):find("ROOMS:0:", 1, true),
  "/api/rooms was not empty before explicit exposure")
Properties["Exposure Room"] = "Garage [1063]"
ExecuteCommand("ADD_EXPOSED_ROOM", {})
assert(tostring(Properties["HA Rooms Exposed"]) == "1", "Add Exposed Room did not update the exposed count")
assert(Properties["Exposed Rooms"] == "Garage [1063]", "Garage was not the sole exposed room")
assert(Properties["Bridge Status"]:find("1 rooms exposed", 1, true),
  "Bridge Status did not immediately report one exposed room: " .. tostring(Properties["Bridge Status"]))
assert(api_get("/api/rooms", 9002):find("ROOMS:1:Garage", 1, true),
  "/api/rooms did not immediately return exactly Garage")
assert(api_get("/api/system/rooms", 9003):find("ROOMS:15:", 1, true),
  "/api/system/rooms did not retain all 15 discovered rooms")
ExecuteCommand("DUMP_DIAGNOSTICS", {})
assert(log_contains("HA ROOMS EXPOSED = 1") and log_contains("exposed rooms: Garage [1063]"),
  "immediate diagnostics did not use authoritative exposure state")
assert(persisted.ExplicitExposedRoomsV1 == nil,
  "persistence-lag fixture did not keep PersistGetValue stale")
local pending_exposure = pending_persisted.ExplicitExposedRoomsV1
assert(type(pending_exposure) == "table" and pending_exposure.schema_version == 1 and
  pending_exposure.room_ids[1] == 1063, "Garage exposure was not queued as a typed persisted set")
ExecuteCommand("ADD_EXPOSED_ROOM", {})
assert(tostring(Properties["HA Rooms Exposed"]) == "1" and Properties["Exposed Rooms"] == "Garage [1063]",
  "duplicate Add Exposed Room created duplicate state")
local watch_sources_before_bulk = Properties["Watch Sources Found"]
local listen_sources_before_bulk = Properties["Listen Sources Found"]
ExecuteCommand("EXPOSE_ALL_ROOMS", {})
assert(tostring(Properties["HA Rooms Exposed"]) == "15",
  "Expose All Rooms did not expose all 15 legitimate discovered rooms")
assert(tostring(Properties["Exposed Rooms"]):find("Garage [1063]", 1, true),
  "Expose All Rooms did not preserve Garage")
assert(api_get("/api/rooms", 9005):find("ROOMS:15:", 1, true),
  "/api/rooms did not publish all 15 rooms after Expose All Rooms")
ExecuteCommand("EXPOSE_ALL_ROOMS", {})
assert(tostring(Properties["HA Rooms Exposed"]) == "15" and
  api_get("/api/rooms", 9006):find("ROOMS:15:", 1, true),
  "repeated Expose All Rooms duplicated room exposure")
assert(Properties["Watch Sources Found"] == watch_sources_before_bulk and
  Properties["Listen Sources Found"] == listen_sources_before_bulk,
  "bulk exposure changed source topology or inventories")
ExecuteCommand("REMOVE_ALL_EXPOSED_ROOMS", {})
assert(tostring(Properties["HA Rooms Exposed"]) == "15",
  "unarmed Remove All Exposed Rooms changed exposure")
Properties["Room Exposure Removal Armed"] = "Yes"
ExecuteCommand("REMOVE_ALL_EXPOSED_ROOMS", {})
assert(tostring(Properties["HA Rooms Exposed"]) == "0" and Properties["Exposed Rooms"] == "None",
  "armed Remove All Exposed Rooms did not clear exposure")
assert(Properties["Room Exposure Removal Armed"] == "No",
  "Remove All Exposed Rooms did not auto-disarm")
ExecuteCommand("EXPOSE_ROOMS_WITH_MEDIA", {})
assert(tostring(Properties["HA Rooms Exposed"]) == "1" and Properties["Exposed Rooms"] == "Garage [1063]",
  "Expose Rooms With Media did not use the resolved Watch/Listen inventories")
Properties["Room Exposure Removal Armed"] = "Yes"
ExecuteCommand("REMOVE_ALL_EXPOSED_ROOMS", {})
Properties["Exposure Room"] = "Garage [1063]"
ExecuteCommand("ADD_EXPOSED_ROOM", {})
assert(Properties["Exposed Rooms"] == "Garage [1063]",
  "Garage exposure was not restored after bulk-action verification")
commit_persistence()
local explicit_exposure_value = persisted.ExplicitExposedRoomsV1
uuid_calls, create_server_calls, room_discovery_calls = 0, 0, 0
load_and_start()
assert(Properties["Exposed Rooms"] == "Garage [1063]" and tostring(Properties["HA Rooms Exposed"]) == "1",
  "Garage exposure did not survive driver restart")
assert(persisted.ExplicitExposedRoomsV1 == explicit_exposure_value, "restart rewrote explicit exposure")
assert(Properties["API Token"] == fresh_token and persisted.ApiTokenV1 == fresh_token and uuid_calls == 0,
  "exposure workflow changed or regenerated the API token")
assert(Properties["Control4 Rooms Discovered"] == "15" and Properties["Control4 Rooms Scanned"] == "15",
  "whole-home discovery changed after exposing Garage")
uuid_calls, create_server_calls, room_discovery_calls = 0, 0, 0
load_and_start()
assert(Properties["Exposed Rooms"] == "Garage [1063]" and tostring(Properties["HA Rooms Exposed"]) == "1",
  "Garage exposure did not survive Director restart model")

-- Discovered TuneIn database favourites retain automatic inventory while
-- Composer Favourite Requested is always the playback boundary.
for _, fixture in ipairs({
    {body = "FAVOURITE_S77960", id = "s77960", media_id = 13247806},
    {body = "FAVOURITE_S198663", id = "s198663", media_id = 13247807},
    {body = "FAVOURITE_S159773", id = "s159773", media_id = 13247808}
  }) do
  local event_count_before, command_count_before = #fired_events, #sent_commands
  local response_text = api_request("POST", "/api/rooms/1063/favourite", fixture.body, 9041)
  assert(response_text:find("202 Accepted", 1, true) and
    response_text:find("FAVOURITE_RESPONSE:composer_fallback:" .. fixture.id, 1, true),
    "automatic TuneIn favourite response omitted Composer fallback: " .. fixture.id)
  assert(#fired_events == event_count_before + 1 and #sent_commands == command_count_before,
    "automatic TuneIn favourite did not fire exactly one Composer event: " .. fixture.id)
  local variables = fired_events[#fired_events].variables
  assert(variables["Target Room ID"] == "1063" and variables["Target Room Name"] == "Garage" and
    variables["Provider"] == "TuneIn" and variables["Favourite ID"] == fixture.id,
    "automatic TuneIn Composer variables were wrong: " .. fixture.id)
end
local event_count_before = #fired_events
local command_count_before_favourite = #sent_commands
local favourite_response = api_request("POST", "/api/rooms/1063/favourite", "FAVOURITE_S20277", 9008)
assert(favourite_response:find("202 Accepted", 1, true) and
  favourite_response:find("FAVOURITE_RESPONSE:composer_fallback:s20277", 1, true),
  "BBC Radio 1Xtra Composer request was not accepted")
assert(#fired_events == event_count_before + 1, "BBC Radio 1Xtra did not fire Favourite Requested exactly once")
assert(#sent_commands == command_count_before_favourite,
  "BBC Radio 1Xtra attempted an unsupported direct playback command")
local bbc_variables = fired_events[#fired_events].variables
assert(bbc_variables["Target Room ID"] == "1063" and bbc_variables["Target Room Name"] == "Garage" and
  bbc_variables["Provider"] == "TuneIn" and bbc_variables["Favourite ID"] == "s20277" and
  bbc_variables["Favourite Name"] == "BBC Radio 1Xtra",
  "BBC Radio 1Xtra Composer variables were not committed before the event")
assert(#favourite_timers > 0 and log_contains("confirmation_result=pending timeout=false"),
  "bounded pending favourite transaction was not created")

-- Digital Media routing is infrastructure evidence only and cannot confirm.
device_variable_values["1063|1000"], device_variable_values["1063|1001"] = 100002, 100002
OnWatchedVariableChanged(1063, 1000, 100002)
assert(not tostring(Properties["Last Favourite Dispatch"]):find("Confirmed", 1, true),
  "Digital Media routing alone falsely confirmed favourite playback")
test_time_ms = test_time_ms + 10000
favourite_timers[#favourite_timers].callback()
assert(tostring(Properties["Last Favourite Dispatch"]):find("Timed out/unconfirmed", 1, true),
  "favourite request did not expire as unconfirmed")

-- A later manual station selection must not revive the expired transaction.
device_variable_values["1063|1031"] = "<media><station>BBC Radio 1Xtra</station><provider>TuneIn</provider></media>"
OnWatchedVariableChanged(1063, 1031, device_variable_values["1063|1031"])
assert(tostring(Properties["Last Favourite Dispatch"]):find("Timed out/unconfirmed", 1, true),
  "manual media feedback after expiry confirmed the old request")

-- A fresh request may confirm only from changed positive station/media
-- identity feedback inside its window, never from routing alone.
device_variable_values["1063|1031"] = ""
OnWatchedVariableChanged(1063, 1031, "")
favourite_response = api_request("POST", "/api/rooms/1063/favourite", "FAVOURITE_S20277", 9009)
assert(favourite_response:find("202 Accepted", 1, true), "second favourite request was not accepted")
device_variable_values["1063|1031"] = "<mediainfo><deviceid>100002</deviceid><medSrcDev>849</medSrcDev>" ..
  "<queueInfo>s20277</queueInfo><streamStatus>status=OK_playing</streamStatus>" ..
  "<artist>BBC Radio 1Xtra</artist></mediainfo>"
OnWatchedVariableChanged(1063, 1031, device_variable_values["1063|1031"])
assert(tostring(Properties["Last Favourite Dispatch"]):find("Confirmed", 1, true) and
  log_contains("confirmation_signal=media_provider_and_favourite_id"),
  "matching provider and station identity feedback did not confirm the current request")

-- A manual TuneIn favourite without a Control4 media ID retains the single
-- Composer fallback; a room without a routed TuneIn service is rejected.
Properties["Favourite Name"], Properties["Favourite Provider"] = "Manual Station", "TuneIn"
Properties["Favourite Provider ID"], Properties["Favourite Subtitle"] = "manual-station", ""
ExecuteCommand("ADD_FAVOURITE", {})
local fallback_events, fallback_commands = #fired_events, #sent_commands
local manual_response = api_request("POST", "/api/rooms/1063/favourite", "FAVOURITE_MANUAL", 9042)
assert(manual_response:find("FAVOURITE_RESPONSE:composer_fallback:manual%-station"),
  "manual favourite without media ID did not report Composer fallback")
assert(#fired_events == fallback_events + 1 and #sent_commands == fallback_commands,
  "manual favourite fallback did not fire exactly one Composer event")
local fallback_variables = fired_events[#fired_events].variables
assert(fallback_variables["Target Room ID"] == "1063" and fallback_variables["Provider"] == "TuneIn" and
  fallback_variables["Favourite ID"] == "manual-station",
  "manual favourite fallback variables were not committed")
local unrouted_events, unrouted_commands = #fired_events, #sent_commands
local unrouted_response = api_request("POST", "/api/rooms/106/favourite", "FAVOURITE_S20277", 9043)
assert(unrouted_response:find("ERROR:", 1, true) and #fired_events == unrouted_events and
  #sent_commands == unrouted_commands, "unrouted room favourite was not rejected without dispatch")
ExecuteCommand("REMOVE_FAVOURITE", {})

-- Manual global favourite editor supports multiple records, optional subtitle,
-- edit/remove, and survives the same restart/update property model.
Properties["Favourite Selection"] = "BBC Radio 1Xtra [TuneIn / s20277]"
OnPropertyChanged("Favourite Selection")
assert(tostring(property_lists["Favourite Selection"]):find("BBC Radio 1Xtra [TuneIn / s20277]", 1, true) and
  Properties["Favourite Selection"] == "BBC Radio 1Xtra [TuneIn / s20277]",
  "existing BBC Radio 1Xtra row did not populate/default Favourite Selection")
assert(Properties["Favourite Name"] == "BBC Radio 1Xtra" and Properties["Favourite Provider"] == "TuneIn" and
  Properties["Favourite Provider ID"] == "s20277" and Properties["Favourite Subtitle"] == "",
  "existing BBC Radio 1Xtra selection did not hydrate editor fields")
Properties["Favourite Name"], Properties["Favourite Provider"] = "KISS STORY", "TuneIn"
Properties["Favourite Provider ID"] = "kiss-story-id"
Properties["Favourite Subtitle"] = "Non-Stop Old Skool & Anthems"
ExecuteCommand("ADD_FAVOURITE", {})
assert(Properties["Favourites"]:find("global|KISS STORY|TuneIn|kiss%-story%-id|Non%-Stop Old Skool & Anthems"),
  "second global favourite with subtitle was not added")
assert(Properties["Favourite Selection"] == "KISS STORY [TuneIn / kiss-story-id]" and
  tostring(Properties["Favourite Mapping Status"]):find("5 global favourites", 1, true),
  "Add Favourite did not immediately retain selection and refresh mapping summary")
local favourites_after_add = Properties["Favourites"]
load_and_start()
assert(Properties["Favourites"] == favourites_after_add,
  "multi-favourite configuration did not survive restart/update model")
Properties["Favourite Selection"] = "KISS STORY [TuneIn / kiss-story-id]"
OnPropertyChanged("Favourite Selection")
Properties["Favourite Name"] = "KISS STORY Updated"
ExecuteCommand("UPDATE_FAVOURITE", {})
assert(Properties["Favourites"]:find("KISS STORY Updated", 1, true) and
  Properties["Favourite Selection"] == "KISS STORY Updated [TuneIn / kiss-story-id]" and
  Properties["Favourite Name"] == "KISS STORY Updated",
  "global favourite edit failed or did not retain the updated selection")
Properties["Favourite Selection"] = "KISS STORY Updated [TuneIn / kiss-story-id]"
ExecuteCommand("REMOVE_FAVOURITE", {})
assert(not Properties["Favourites"]:find("kiss-story-id", 1, true) and
  Properties["Favourites"]:find("BBC Radio 1Xtra|TuneIn|s20277", 1, true),
  "global favourite removal lost the migrated BBC Radio 1Xtra mapping")
assert(Properties["Favourite Selection"] == "None" and Properties["Favourite Name"] == "" and
  Properties["Favourite Provider ID"] == "" and Properties["Favourite Subtitle"] == "",
  "Remove Favourite did not clear the selector/editor fields")

-- Remote commands are capability-adapted. Satellite navigation retains its
-- proven direct path; Generic Media Player navigation is rejected before any
-- dispatch, while its documented playback commands remain available.
device_variable_values["1063|1000"], device_variable_values["1063|1002"] = 2393, 2393
local command_count = #sent_commands
assert(api_request("POST", "/api/rooms/1063/left", "{}", 9010):find("202 Accepted", 1, true),
  "satellite LEFT command was not accepted")
assert(api_request("POST", "/api/rooms/1063/right", "{}", 9011):find("202 Accepted", 1, true),
  "satellite RIGHT command was not accepted")
assert(#sent_commands == command_count + 2 and sent_commands[#sent_commands - 1].device_id == 2393 and
  sent_commands[#sent_commands - 1].command == "LEFT" and sent_commands[#sent_commands].command == "RIGHT",
  "satellite remote adapter changed the proven direct command target")
device_variable_values["1063|1000"], device_variable_values["1063|1002"] = 2579, 2579
command_count = #sent_commands
assert(api_request("POST", "/api/rooms/1063/left", "{}", 9012):find("409 Conflict", 1, true),
  "Generic Media Player LEFT did not fail safely")
assert(#sent_commands == command_count, "unsupported Apple TV navigation reached SendToDevice")
assert(api_request("POST", "/api/rooms/1063/play", "{}", 9013):find("202 Accepted", 1, true),
  "documented Generic Media Player PLAY was rejected")
assert(#sent_commands == command_count + 1 and sent_commands[#sent_commands].device_id == 2579 and
  sent_commands[#sent_commands].command == "PLAY", "Generic Media Player playback adapter targeted the wrong proxy")
device_variable_values["1063|1000"], device_variable_values["1063|1002"] = 2659, 2659
command_count = #sent_commands
assert(api_request("POST", "/api/rooms/1063/right", "{}", 9014):find("409 Conflict", 1, true),
  "unknown source command capability did not fail safely")
assert(#sent_commands == command_count, "unknown command target reached SendToDevice")
assert(log_contains("command_adapter=satellite_proxy") and log_contains("command_adapter=generic_media_player") and
  log_contains("command_adapter=unsupported") and log_contains("dispatch_duration_ms="),
  "remote command adapter diagnostics were incomplete")

Properties["Exposure Room"] = "Garage [1063]"
ExecuteCommand("REMOVE_EXPOSED_ROOM", {})
assert(tostring(Properties["HA Rooms Exposed"]) == "0" and Properties["Exposed Rooms"] == "None",
  "Remove Exposed Room did not immediately clear Garage")
assert(Properties["Bridge Status"]:find("No rooms exposed", 1, true),
  "Bridge Status did not immediately report zero exposed rooms")
assert(api_get("/api/rooms", 9004):find("ROOMS:0:", 1, true),
  "/api/rooms was not empty immediately after removal")
commit_persistence()
uuid_calls, create_server_calls, room_discovery_calls = 0, 0, 0
load_and_start()
assert(Properties["Exposed Rooms"] == "None" and tostring(Properties["HA Rooms Exposed"]) == "0",
  "removed exposure returned after restart")

-- A later ONLINE callback clears only a stale listener error, without masking
-- unrelated diagnostic errors.
OnServerStatusChanged(8240, "OFFLINE")
assert(Properties["Last Error"] == "listener error: OFFLINE", "OFFLINE listener error was not recorded")
OnServerStatusChanged(8240, "ONLINE")
assert(Properties["Last Error"] == "None" and Properties["Bridge Status"]:find("Listening on", 1, true),
  "healthy ONLINE listener retained a stale OFFLINE error")

-- The diagnostic action must use the completed production decision cache and
-- must not modify configuration, persistence, listener state, or source state.
Properties["Diagnostic Source"] = "Source Device A [2393]"
local token_before_trace = persisted.ApiTokenV1
local sources_before_trace = Properties["Room Source IDs"]
local servers_before_trace = create_server_calls
ExecuteCommand("TRACE_SOURCE_DECISION", {})
assert(log_contains("SOURCE DECISION TRACE"), "source decision trace did not run")
assert(log_contains("device_id=2393"), "source decision trace used the wrong proxy")
assert(log_contains("classify_source_result="), "source decision trace omitted production classification")
assert(log_contains("downstream_semantics.kind=watch"), "trace omitted downstream semantic kind")
assert(log_contains("downstream_semantics.explicit_source_output="), "trace omitted explicit output evidence")
assert(log_contains("classifier_first_matched_branch="), "trace omitted the first classifier branch")
assert(persisted.ApiTokenV1 == token_before_trace, "trace modified persisted token state")
assert(Properties["Room Source IDs"] == sources_before_trace, "trace modified source configuration")
assert(create_server_calls == servers_before_trace, "trace modified listener state")

-- The reset is a guarded source/site operation. An unarmed invocation must be
-- a complete no-op; the armed invocation clears discovery state while retaining
-- core bridge configuration, explicit exposure, and global favourites.
Properties["Room Source IDs"] = "1063|watch|2393|Source Device A"
Properties["Watch Sources"] = "Source Device A|2393"
Properties["Listen Sources"] = "Legacy Listen|88"
Properties["Source Classification Overrides"] = "2393|physical_source|watch|visible|Source A"
Properties["Favourites"] = "BBC Radio 1Xtra|TuneIn|s20277;Garage|BBC Radio 1Xtra|TuneIn|s20277;Garage|Legacy Station|TuneIn|s999"
persisted.LearnedSourcesV1 = "OLD_LEARNED_STATE"
persisted.ExplicitExposedRoomsV1 = "EXPOSURE_SENTINEL"
local port_before_reset, enabled_before_reset = Properties["Listening Port"], Properties["Bridge Enabled"]
ExecuteCommand("FORGET_SITE_DISCOVERY_STATE", {})
assert(Properties["Room Source IDs"] ~= "", "unarmed reset partially cleared source configuration")
assert(persisted.LearnedSourcesV1 == "OLD_LEARNED_STATE", "unarmed reset partially cleared persistence")
assert(log_contains("Discovery reset refused - not armed"), "unarmed reset refusal was not logged")

Properties["Discovery Reset Armed"] = "Yes"
ExecuteCommand("FORGET_SITE_DISCOVERY_STATE", {})
assert(Properties["Room Source IDs"] == "", "armed reset retained manual assignments")
assert(Properties["Watch Sources"] == "" and Properties["Listen Sources"] == "",
  "armed reset retained legacy source rows")
assert(Properties["Source Classification Overrides"] == "", "armed reset retained source overrides")
assert(persisted.LearnedSourcesV1 ~= "OLD_LEARNED_STATE", "armed reset retained learned persistence")
assert(persisted.ApiTokenV1 == fresh_token and Properties["API Token"] == fresh_token,
  "armed reset changed the API token")
assert(persisted.ExplicitExposedRoomsV1 == "EXPOSURE_SENTINEL", "armed reset changed explicit exposure persistence")
assert(Properties["Exposed Rooms"] == "Garage [1063]", "explicit exposure was not restored after reset")
assert(Properties["Listening Port"] == port_before_reset, "armed reset changed listener port")
assert(Properties["Bridge Enabled"] == enabled_before_reset, "armed reset changed bridge enabled state")
assert(Properties["Favourites"] == "BBC Radio 1Xtra|TuneIn|s20277;Legacy Station|TuneIn|s999",
  "armed reset did not preserve/normalise global favourites")
assert(Properties["Discovery Reset Armed"] == "No", "armed reset did not auto-disarm")
assert(log_contains("FORGET SITE DISCOVERY STATE - COMPLETE"), "reset completion was not logged")

uuid_calls, create_server_calls, room_discovery_calls = 0, 0, 0
load_and_start()
assert(Properties["API Token"] == fresh_token, "token changed across restart")
assert(persisted.ApiTokenV1 == fresh_token and uuid_calls == 0, "restart regenerated the token")
assert(create_server_calls == 1 and room_discovery_calls == 1, "restart did not initialize")

local configured = string.rep("A", 64)
Properties["API Token"], persisted.ApiTokenV1 = configured, nil
uuid_calls, create_server_calls, room_discovery_calls = 0, 0, 0
load_and_start()
assert(Properties["API Token"] == configured, "configured upgrade token changed")
assert(persisted.ApiTokenV1 == configured and uuid_calls == 0, "configured token was not retained")
assert(create_server_calls == 1 and room_discovery_calls == 1, "upgrade did not initialize")
print = original_print
original_print("CONTROL4 FRESH INSTALL HARNESS = PASS")
