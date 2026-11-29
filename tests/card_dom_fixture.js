(async()=>{
const assert = require("assert");

class FakeNode {
  constructor(){ this.innerHTML=""; this.listeners={}; }
  addEventListener(name,handler){ this.listeners[name]=handler; }
  contains(){ return true; }
  querySelector(){ return null; }
  querySelectorAll(){ return []; }
}
class FakeHTMLElement {
  attachShadow(){ this.shadowRoot=new FakeNode(); return this.shadowRoot; }
  dispatchEvent(){}
}
const registry = new Map();
global.HTMLElement = FakeHTMLElement;
global.CustomEvent = class {};
global.document = {createElement:()=>({})};
global.customElements = {define:(name,value)=>registry.set(name,value),get:name=>registry.get(name)};
global.window = global;
const storedRooms=new Map();
global.localStorage={getItem:key=>storedRooms.get(key)||null,setItem:(key,value)=>storedRooms.set(key,String(value)),removeItem:key=>storedRooms.delete(key)};

require("../frontend/dps-control4-room-card.js");
const Card = registry.get("dps-control4-room-card");
const watchSources = [
  {device_id:2579,name:"Apple TV",driver:"apple_tv.c4z",classification:"physical_source"},
  {device_id:2393,name:"Sky Q",classification:"physical_source"},
  {device_id:1489,name:"Sky Q 4K UHD",classification:"physical_source"},
  {device_id:2659,name:"Sony Playstation 5",classification:"physical_source"},
  {device_id:2186,name:"Xbox Series X",classification:"physical_source"},
];
const listenSources = Array.from({length:16},(_,index)=>({device_id:2200+index,name:index===0?"TuneIn":`Listen Service ${index+1}`,classification:"receiver_service"}));

function render(state, attributes={}, tab="") {
  const card=new Card();
  card.setConfig({entity:"media_player.garage"});
  card._tab=tab;
  card.hass={states:{"media_player.garage":{entity_id:"media_player.garage",state,attributes:{friendly_name:"Garage",watch_sources:watchSources,listen_sources:listenSources,volume_level:.34,...attributes}}},callService(){}};
  return card.shadowRoot.innerHTML;
}

function cardWithCalls(attributes) {
  const calls=[];
  const card=new Card();
  card.setConfig({entity:"media_player.garage"});
  card.hass={states:{"media_player.garage":{entity_id:"media_player.garage",state:"on",attributes:{friendly_name:"Garage",watch_sources:watchSources,listen_sources:listenSources,volume_level:.34,...attributes}}},callService(...args){calls.push(args);}};
  return {card,calls};
}

const off=render("off");
assert.strictEqual((off.match(/data-source-kind="watch"/g)||[]).length,5,"room-off fixture must render five Watch source chips");
for(const name of ["Apple TV","Sky Q","Sky Q 4K","PS5","Xbox Series X"]) assert(off.includes(name),`${name} chip missing while room off`);
assert(off.includes("ROOM OFF"));
assert(off.includes("Xbox Series X"),"Xbox must be fully present in the source grid");
assert(off.includes("grid-template-columns:repeat(auto-fit,minmax(145px,1fr))"),"Watch sources must use the full-width responsive grid");
assert(off.includes("@container (max-width:760px)"),"card must respond to its Sections container width");
assert(off.includes("grid-template-columns:minmax(0,2fr) minmax(240px,1fr)"),"lower content must use the requested two-thirds/one-third split");
assert(off.includes("white-space:nowrap"),"source labels must not wrap character-by-character");
assert(!off.includes("overflow-x:auto"),"source grid must not scroll horizontally");
assert(off.includes('data-tab="watch"')&&off.includes('data-tab="listen"'),"Watch/Listen tabs missing");
const listen=render("on",{},"listen");
const group=cardWithCalls({control4_room_id:"1",active_source_kind:"listen",audio_session:{supported:true,session_id:"7",owner_room_id:"1",member_room_ids:["1"]}});
group.card._tab="listen";
group.card._hass.entities={"media_player.garage":{config_entry_id:"bridge"},"media_player.garden":{config_entry_id:"bridge"},"media_player.foreign":{config_entry_id:"other"}};
group.card._hass.states["media_player.garden"]={entity_id:"media_player.garden",state:"off",attributes:{friendly_name:"Garden",control4_room_id:"2",listen_sources:listenSources,audio_session:{supported:true,member_room_ids:[]}}};
group.card._hass.states["media_player.foreign"]={entity_id:"media_player.foreign",state:"on",attributes:{friendly_name:"Other bridge",control4_room_id:"3",audio_session:{supported:true,session_id:"9",member_room_ids:["3"]}}};
group.card.render();
assert(group.card._lastMarkup.includes('aria-label="Audio rooms"')&&group.card._lastMarkup.includes('data-group-action="add"'));
assert(group.card._lastMarkup.includes('data-group-entity="media_player.garden"'));
assert(!group.card._lastMarkup.includes('data-group-entity="media_player.foreign"'));
group.card._hass.states["media_player.garage"].attributes.audio_session.source_device_id=500;
group.card._hass.states["media_player.garden"].attributes.audio_session.can_receive_source_ids=["600"];
group.card.render();
assert(!group.card._lastMarkup.includes('data-group-entity="media_player.garden"'),"unwired room must not be offered for this source");
group.card._hass.states["media_player.garden"].attributes.audio_session.can_receive_source_ids=["500"];
group.card.render();
assert(group.card._lastMarkup.includes('data-group-entity="media_player.garden"'),"routed shared-source room must be offered");
await group.card.groupCommand("add","media_player.garden");
assert.deepStrictEqual(group.calls,[["media_player","join",{entity_id:"media_player.garage",group_members:["media_player.garden"]}]]);
assert.deepStrictEqual(group.card._hass.states["media_player.garage"].attributes.audio_session.member_room_ids,["1"],"dispatch must not invent group membership");
group.calls.length=0;
await group.card.groupCommand("leave","media_player.garden");
assert.deepStrictEqual(group.calls,[["media_player","unjoin",{entity_id:"media_player.garden"}]]);
group.card._tab="watch";group.card.render();
assert(!group.card._lastMarkup.includes('aria-label="Audio rooms"'),"audio groups belong only under Listen");
group.card._tab="listen";
group.card._hass.states["media_player.garage"].attributes.audio_session={supported:true,member_room_ids:[]};
group.card._hass.states["media_player.garden"].attributes.audio_session={supported:true,session_id:"7",member_room_ids:["2"]};
group.card.render();
assert(group.card._lastMarkup.includes('data-group-action="join"'));
group.calls.length=0;
await group.card.groupCommand("join","media_player.garden");
assert.deepStrictEqual(group.calls,[["media_player","join",{entity_id:"media_player.garden",group_members:["media_player.garage"]}]]);
const audioFavourites={favourites:[{id:"radio-1",name:"Radio favourite"}]};
assert(render("off",audioFavourites,"listen").includes('data-favourite="radio-1"'),"Listen must show audio favourites even when the room is off");
for(const state of ["off","on"])assert(!render(state,audioFavourites,"watch").includes('data-favourite="radio-1"'),"Watch must never show audio favourites");
assert.strictEqual((listen.match(/data-source-kind="listen"/g)||[]).length,16,"Listen tab must render all 16 sources");
assert.strictEqual((listen.match(/data-source-kind="watch"/g)||[]).length,0,"Listen tab must not leave a vertical Watch rail");

const apple=render("on",{active_source_name:"Apple TV",active_source_kind:"watch",active_source_id:2579,source_mapping_key:"watch:2579",control_adapter:"home_assistant_remote",resolved_control_adapter:"home_assistant_remote",mapped_media_player:"media_player.garage_apple_tv",mapped_remote_entity:"remote.garage",available_controls:["up","down","left","right","select","back","home","play_pause"]});
assert(apple.includes('data-source-id="2579"'));
assert(apple.includes('data-command="up"')&&apple.includes('data-command="down"')&&apple.includes('data-command="left"')&&apple.includes('data-command="right"'),"Apple TV directional pad missing");
assert(apple.includes('data-command="select"')&&apple.includes('data-command="back"')&&apple.includes('data-command="home"')&&apple.includes('data-command="play_pause"'),"Apple TV action controls missing");
assert(apple.includes('source-chip active')&&apple.includes("Apple TV"),"active mapped source not highlighted");
assert(apple.includes('data-mapping-key="watch:2579"'),"Apple TV proxy mapping key missing");
assert(apple.includes('data-media-player="media_player.garage_apple_tv"'),"mapped Apple TV media player missing");
assert(apple.includes('data-remote="remote.garage"'),"mapped Apple TV remote missing");
const mapped=cardWithCalls({active_source_name:"Apple TV",active_source_kind:"watch",active_source_id:2579,resolved_control_adapter:"home_assistant_remote",mapped_remote_entity:"remote.garage_apple_tv",available_controls:["left"]});
await mapped.card.remoteCommand("left");
assert.deepStrictEqual(mapped.calls,[["remote","send_command",{entity_id:"remote.garage_apple_tv",command:["left"]}]],"Apple TV command must use only the mapped HA remote");

const sky=render("on",{active_source_name:"Sky Q",active_source_kind:"watch",active_source_id:2393,control_adapter:"control4_native",resolved_control_adapter:"control4_native",available_controls:["up","down","left","right","select","back","home","channel_up","channel_down","play","pause","guide","info","recordings","exit","rewind","fast_forward","record","red","green","yellow","blue",...Array.from({length:10},(_,i)=>`digit_${i}`)]});
assert(sky.includes('data-source-id="2393"'));
assert(sky.includes('data-command="up"')&&sky.includes('data-command="channel_up"'),"native Control4 remote pad missing");
assert(sky.includes('source-chip active')&&sky.includes("Sky Q"),"active native source not highlighted");

assert(sky.includes('aria-label="Channel number keypad"'));
for(const command of ["guide","info","recordings","exit","rewind","fast_forward","record","red","green","yellow","blue",...Array.from({length:10},(_,i)=>`digit_${i}`)])assert(sky.includes(`data-command="${command}"`),`Sky ${command} missing`);
assert(sky.includes('class="handset sky"')&&sky.includes('Change source')&&sky.includes('class="watching"'));
assert(apple.includes('class="handset apple"')&&!apple.includes('aria-label="Channel number keypad"'));
const sequenced=cardWithCalls({active_source_id:2393,resolved_control_adapter:"control4_native",available_controls:["digit_1","digit_0","guide"]});
await Promise.all([sequenced.card.remoteCommand("digit_1"),sequenced.card.remoteCommand("digit_0"),sequenced.card.remoteCommand("digit_1")]);
assert.deepStrictEqual(sequenced.calls.map(call=>call[2].media_content_id),["digit_1","digit_0","digit_1"],"repeated digits must retain order");
let release;
sequenced.card._hass.callService=(...args)=>{sequenced.calls.push(args);return new Promise(resolve=>release=resolve);};
const initial=sequenced.card.remoteCommand("guide");
await Promise.resolve();
const stale=sequenced.card.remoteCommand("digit_1");
sequenced.card._hass.states["media_player.garage"].attributes.active_source_id=2579;
release();await Promise.all([initial,stale]);
assert.strictEqual(sequenced.calls.length,4,"queued key must not reach a newly selected source");
const applePlayback=cardWithCalls({active_source_id:2579,resolved_control_adapter:"home_assistant_remote",mapped_remote_entity:"remote.garage",mapped_media_player:"media_player.apple",available_controls:["play_pause","rewind"]});
applePlayback.card._hass.states["media_player.apple"]={state:"playing",attributes:{}};
await applePlayback.card.remoteCommand("play_pause");await applePlayback.card.remoteCommand("rewind");
assert.deepStrictEqual(applePlayback.calls.map(call=>call[2].command),[["pause"],["skip_backward"]]);

const unavailable=render("off",{watch_sources:[],listen_sources:[]});
assert(unavailable.includes("No AV sources discovered for this room. Refresh AV rooms in Control4."),"empty inventory diagnostic missing");
const missing=render("on",{active_source_name:"Apple TV",active_source_kind:"watch",active_source_id:2579,resolved_control_adapter:"none",available_controls:[]});
assert(missing.includes("Remote mapping unavailable"),"missing mapping warning must be visible");
const xbox=render("on",{active_source_name:"Xbox Series X",active_source_kind:"watch",active_source_id:2186,resolved_control_adapter:"none",available_controls:[]});
assert(xbox.includes("Source status")&&!xbox.includes("Remote mapping unavailable"),"Xbox must show status without fake remote controls");
const tunein=render("on",{active_source_name:"Digital Media",active_source_kind:"listen",active_source_id:849,selected_favourite:"BBC Radio 1Xtra",station_name:"BBC Radio 1Xtra",listen_sources:[{device_id:849,name:"TuneIn",classification:"media_service"}],available_controls:[]});
assert(tunein.includes("TuneIn · BBC Radio 1Xtra"),"TuneIn must display station identity instead of Digital Media");
const hidden=render("on",{active_source_kind:"listen",active_source_id:2232,listen_sources:[
  {device_id:849,name:"TuneIn",classification:"media_service",visible_in_home_assistant:true},
  {device_id:2232,name:"Onkyo Radiko 2",classification:"receiver_service",visible_in_home_assistant:false},
]},"listen");
assert(hidden.includes('data-source-id="849"'),"visible Listen source missing");
assert(!hidden.includes('data-source-id="2232"'),"hidden Listen source leaked into picker");
assert(hidden.includes("Onkyo Radiko 2"),"hidden active source must remain visible in the media/status area");
const grid=new Card().getGridOptions();
assert.deepStrictEqual(grid,{columns:12,min_columns:6,rows:"auto"},"Sections grid contract changed");

function mobileHass(overrides={},unrelatedState="off") {
  return {
    states:{
      "media_player.garage":{entity_id:"media_player.garage",state:"on",attributes:{
        friendly_name:"Garage",watch_sources:watchSources.map(source=>({...source})),listen_sources:listenSources.map(source=>({...source})),
        active_source_name:"Apple TV",active_source_kind:"watch",active_source_id:2579,
        media_title:"Home",volume_level:.34,is_volume_muted:false,...overrides,
      }},
      "light.unrelated":{entity_id:"light.unrelated",state:unrelatedState,attributes:{brightness:unrelatedState==="on"?180:0}},
    },
    callService(){},
  };
}

const mobile=new Card();
mobile.setConfig({entity:"media_player.garage"});
global.scrollY=684;
mobile.hass=mobileHass();
const initialRootBuilds=mobile._rootBuildCount;
const initialRenders=mobile._renderCount;
for(let index=0;index<20;index++)mobile.hass=mobileHass({},index%2?"on":"off");
assert.strictEqual(mobile._renderCount,initialRenders,"unrelated/unchanged hass updates must be ignored");
assert.strictEqual(mobile._rootBuildCount,initialRootBuilds,"20 passive updates must not rebuild ha-card");
assert.strictEqual(global.scrollY,684,"mobile page scroll position changed during passive updates");

mobile.hass=mobileHass({volume_level:.57});
assert(mobile._lastMarkup.includes('value="57"')&&mobile._lastMarkup.includes("57%"),"volume update did not render");
assert.strictEqual(mobile._rootBuildCount,initialRootBuilds,"volume update rebuilt ha-card");
mobile.hass=mobileHass({volume_level:.57,active_source_name:"Sky Q",active_source_id:2393,media_title:"Sky News"});
assert(mobile._lastMarkup.includes("Sky News")&&mobile._lastMarkup.includes('data-source-id="2393"'),"active source/media update did not render");
assert.strictEqual(mobile._rootBuildCount,initialRootBuilds,"active source update rebuilt ha-card");
mobile._tab="listen";
mobile.render();
mobile.hass=mobileHass({volume_level:.58,active_source_name:"Sky Q",active_source_id:2393,media_title:"Sky Sports News"});
assert.strictEqual(mobile._tab,"listen","Watch/Listen tab state was not preserved");
assert(mobile._lastMarkup.includes('source-tab active" data-key="tab:listen"'),"preserved Listen tab was not rendered active");
const visibilityListen=listenSources.map((source,index)=>({...source,visible_in_home_assistant:index!==1}));
mobile.hass=mobileHass({listen_sources:visibilityListen,volume_level:.58,active_source_name:"Sky Q",active_source_id:2393,media_title:"Sky Sports News"});
assert(!mobile._lastMarkup.includes('data-source-id="2201"'),"visibility update did not hide source");
assert.strictEqual(mobile._rootBuildCount,initialRootBuilds,"visibility update rebuilt ha-card");
assert.strictEqual(global.scrollY,684,"mobile page scroll position changed during live updates");

function roomState(entity_id,name,state,watch,listen,attributes={}) {
  return {entity_id,state,attributes:{friendly_name:name,control4_room_id:attributes.control4_room_id||name.toLowerCase(),watch_sources:watch,listen_sources:listen,volume_level:attributes.volume_level??.25,...attributes}};
}
function multiRoomHass() {
  const calls=[];
  return {
    states:{
      "media_player.garage":roomState("media_player.garage","Garage","off",watchSources,listenSources,{control4_room_id:"1063"}),
      "media_player.lounge":roomState("media_player.lounge","Lounge","on",[{device_id:9001,name:"Lounge Sky",classification:"physical_source"}],[{device_id:9002,name:"Lounge Spotify",classification:"media_service"}],{control4_room_id:"1064",active_source_kind:"listen",active_source_id:9002,active_source_name:"Lounge Spotify",media_title:"Lounge track",volume_level:.72}),
      "media_player.attic":roomState("media_player.attic","Attic","on",[{device_id:9100,name:"Other bridge source"}],[],{control4_room_id:"2001"}),
      "media_player.apple_tv":{entity_id:"media_player.apple_tv",state:"playing",attributes:{friendly_name:"Apple TV"}},
    },
    entities:{
      "media_player.garage":{entity_id:"media_player.garage",device_id:"room-garage",config_entry_id:"entry-one",platform:"dps_control4"},
      "media_player.lounge":{entity_id:"media_player.lounge",device_id:"room-lounge",config_entry_id:"entry-one",platform:"dps_control4"},
      "media_player.attic":{entity_id:"media_player.attic",device_id:"room-attic",config_entry_id:"entry-two",platform:"dps_control4"},
      "media_player.apple_tv":{entity_id:"media_player.apple_tv",device_id:"apple-tv",config_entry_id:"apple-entry",platform:"apple_tv"},
    },
    devices:{
      "room-garage":{id:"room-garage",via_device_id:"bridge-one",config_entries:["entry-one"]},
      "room-lounge":{id:"room-lounge",via_device_id:"bridge-one",config_entries:["entry-one"]},
      "room-attic":{id:"room-attic",via_device_id:"bridge-two",config_entries:["entry-two"]},
    },
    callService(...args){calls.push(args);},calls,
  };
}

storedRooms.clear();
const multiHass=multiRoomHass();
const multi=new Card();
multi.setConfig({entity:"media_player.garage"});
multi.hass=multiHass;
assert.deepStrictEqual(multi.relatedRooms().map(room=>room.entity_id),["media_player.garage","media_player.lounge"],"room discovery must stay inside the configured integration entry");
assert(multi._lastMarkup.includes("Garage")&&multi._lastMarkup.includes("Lounge"),"room selector options missing");
assert(!multi._lastMarkup.includes("Attic")&&!multi._lastMarkup.includes('value="media_player.apple_tv"'),"unrelated media players leaked into room selector");
const multiRootBuilds=multi._rootBuildCount;
multi.selectRoom("media_player.lounge");
assert.strictEqual(multi.currentEntity(),"media_player.lounge","room switch did not change runtime entity");
assert.strictEqual(multi.config.entity,"media_player.garage","room switch mutated configured default entity");
assert.strictEqual(multi._tab,"listen","active Listen source did not select the Listen tab");
assert(multi._lastMarkup.includes("Lounge track")&&multi._lastMarkup.includes("Lounge Spotify")&&multi._lastMarkup.includes("72%"),"selected room media, sources, or volume remained stale");
assert(!multi._lastMarkup.includes('data-source-id="2579"'),"previous room source inventory remained after room switch");
assert.strictEqual(multi._rootBuildCount,multiRootBuilds,"room switch replaced ha-card");
multi.call("turn_off");
assert.deepStrictEqual(multiHass.calls.at(-1),["media_player","turn_off",{entity_id:"media_player.lounge"}],"service call did not target runtime room");
assert.strictEqual(storedRooms.get("dps-control4-room-card:selected-room:media_player.garage"),"media_player.lounge","selected room was not persisted");

const restored=new Card();
restored.setConfig({entity:"media_player.garage"});
restored.hass=multiRoomHass();
assert.strictEqual(restored.currentEntity(),"media_player.lounge","saved room was not restored");
storedRooms.set("dps-control4-room-card:selected-room:media_player.garage","media_player.missing");
const fallback=new Card();
fallback.setConfig({entity:"media_player.garage"});
fallback.hass=multiRoomHass();
assert.strictEqual(fallback.currentEntity(),"media_player.garage","invalid saved room did not fall back to configured entity");
const fixed=new Card();
fixed.setConfig({entity:"media_player.garage",show_room_selector:false});
fixed.hass=multiRoomHass();
assert.strictEqual(fixed.currentEntity(),"media_player.garage","disabled selector did not keep the card fixed");
assert(!fixed._lastMarkup.includes('<select class="room-selector"'),"disabled selector was still rendered");

storedRooms.set("dps-control4-room-card:selected-room:media_player.garage","media_player.lounge");
const hiddenLounge=new Card();
hiddenLounge.setConfig({entity:"media_player.garage",hidden_rooms:["media_player.lounge"]});
hiddenLounge.hass=multiRoomHass();
assert.deepStrictEqual(hiddenLounge.selectableRooms().map(room=>room.entity_id),["media_player.garage"],"hidden room remained selectable");
assert.strictEqual(hiddenLounge.currentEntity(),"media_player.garage","hidden saved selection did not fall back safely");
assert(!hiddenLounge._lastMarkup.includes('<option value="media_player.lounge"'),"hidden Lounge remained in the room dropdown");
assert(multiRoomHass().states["media_player.lounge"],"room visibility removed the HA entity fixture");

const hiddenDefault=new Card();
hiddenDefault.setConfig({entity:"media_player.garage",hidden_rooms:["media_player.garage"]});
hiddenDefault.hass=multiRoomHass();
assert.strictEqual(hiddenDefault.config.entity,"media_player.garage","hiding the default invalidated configured entity");
assert.strictEqual(hiddenDefault.currentEntity(),"media_player.lounge","hidden default did not select the first shown room");
assert(!hiddenDefault._lastMarkup.includes('<option value="media_player.garage"'),"hidden default remained in the dropdown");

const hiddenAll=new Card();
hiddenAll.setConfig({entity:"media_player.garage",hidden_rooms:["media_player.garage","media_player.lounge"]});
hiddenAll.hass=multiRoomHass();
assert.strictEqual(hiddenAll.currentEntity(),"media_player.garage","zero shown rooms did not gracefully fall back to configured default");
assert(hiddenAll._lastMarkup.includes("No rooms shown")&&hiddenAll._lastMarkup.includes("disabled"),"zero-room fallback did not explain and disable the selector");
const visibilityRootBuilds=hiddenAll._rootBuildCount;
hiddenAll.setConfig({entity:"media_player.garage",hidden_rooms:[]});
assert.strictEqual(hiddenAll._rootBuildCount,visibilityRootBuilds,"room visibility config rebuilt ha-card");
assert.deepStrictEqual(hiddenAll.selectableRooms().map(room=>room.entity_id),["media_player.garage","media_player.lounge"],"show-all configuration did not restore rooms");

console.log("DOM fixtures: room-off=5 watch sources, listen=16 sources, hidden picker source=PASS, hidden active source=PASS, Apple TV remote=PASS, Sky remote=PASS, responsive Sections grid=PASS, mapping warning=PASS, mobile-20-updates=PASS, root-preserved=PASS, tab-preserved=PASS, live-fields=PASS, multi-room-discovery=PASS, room-switch=PASS, persistence=PASS, fixed-room=PASS, room-visibility=PASS, hidden-default=PASS, zero-room-fallback=PASS");

const audioOnly=render("off",{watch_sources:[],listen_sources:[listenSources[0]]});
assert(audioOnly.includes('data-source-kind="listen"'),"audio-only room must start in Listen while off");
assert(!audioOnly.includes('data-tab="watch"'),"audio-only room must not offer Watch");
assert(!audioOnly.includes('data-source-kind="watch"'),"audio-only room must not render video sources");
const staleAudioTab=render("on",{watch_sources:[],listen_sources:[listenSources[0]],active_source_kind:"watch"},"watch");
assert(staleAudioTab.includes('data-source-kind="listen"'),"stale Watch tab must fall back to Listen");
const videoOnly=render("off",{watch_sources:watchSources,listen_sources:[]});
assert(!videoOnly.includes('data-tab="listen"'),"video-only room must not offer Listen");
const noAV=render("off",{watch_sources:[],listen_sources:[]});
assert(noAV.includes('No AV sources discovered'),"no-source room needs an honest discovery message");

})().catch(error=>{console.error(error);process.exitCode=1;});
