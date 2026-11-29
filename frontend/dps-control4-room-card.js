// DP-Solutions Control4 Room Card v0.13.0
function dpsEsc(value){return String(value??"").replace(/[&<>"']/g,char=>({"&":"&amp;","<":"&lt;",">":"&gt;","\"":"&quot;","'":"&#39;"}[char]));}
function dpsRegistryValue(collection,key){if(!collection)return null;if(typeof collection.get==="function")return collection.get(key)||null;if(Array.isArray(collection))return collection.find(item=>item?.entity_id===key||item?.id===key)||null;return collection[key]||null;}
function dpsConfigEntryIds(hass,entityId){
  const entity=dpsRegistryValue(hass?.entities,entityId);
  const device=dpsRegistryValue(hass?.devices,entity?.device_id);
  return [...new Set([entity?.config_entry_id,...(entity?.config_entry_ids||[]),...(entity?.config_entries||[]),...(device?.config_entries||[]),...(device?.config_entry_ids||[])].filter(Boolean))];
}
function dpsRelatedRooms(hass,initial){
  if(!hass)return[];
  const candidates=Object.values(hass.states||{}).filter(state=>state.entity_id?.startsWith("media_player.")&&state.attributes?.control4_room_id);
  if(!initial)return candidates.sort((left,right)=>String(left.attributes.friendly_name||left.entity_id).localeCompare(String(right.attributes.friendly_name||right.entity_id),undefined,{numeric:true,sensitivity:"base"}));
  const baseEntity=dpsRegistryValue(hass.entities,initial);
  const baseDevice=dpsRegistryValue(hass.devices,baseEntity?.device_id);
  const baseEntries=dpsConfigEntryIds(hass,initial);
  const baseBridge=baseDevice?.via_device_id||"";
  return candidates.filter(state=>{
    if(state.entity_id===initial)return true;
    const candidateEntity=dpsRegistryValue(hass.entities,state.entity_id);
    const candidateDevice=dpsRegistryValue(hass.devices,candidateEntity?.device_id);
    const candidateEntries=dpsConfigEntryIds(hass,state.entity_id);
    if(baseEntries.length&&candidateEntries.length)return candidateEntries.some(entry=>baseEntries.includes(entry));
    if(baseBridge&&candidateDevice?.via_device_id)return candidateDevice.via_device_id===baseBridge;
    return false;
  }).sort((left,right)=>String(left.attributes.friendly_name||left.entity_id).localeCompare(String(right.attributes.friendly_name||right.entity_id),undefined,{numeric:true,sensitivity:"base"}));
}

class DPSControl4RoomCardEditor extends HTMLElement {
  constructor(){super();this.attachShadow({mode:"open"});}
  set hass(value){
    this._hass=value;
    const signature=JSON.stringify(this.rooms().map(state=>[state.entity_id,state.attributes.friendly_name,state.attributes.control4_room_id]));
    if(signature===this._roomSignature)return;
    this._roomSignature=signature;
    this.render();
  }
  setConfig(value){const changed=JSON.stringify(this._config||{})!==JSON.stringify(value||{});this._config={...value};if(changed)this.render();}
  rooms(){return dpsRelatedRooms(this._hass,this._config?.entity);}
  updateConfig(changes,resetVisibility=false){
    const config={...this._config,...changes};
    if(resetVisibility)delete config.hidden_rooms;
    this.dispatchEvent(new CustomEvent("config-changed",{bubbles:true,composed:true,detail:{config}}));
  }
  render(){
    if(!this._hass)return;
    const rooms=this.rooms();
    const hidden=new Set(Array.isArray(this._config?.hidden_rooms)?this._config.hidden_rooms:[]);
    this.shadowRoot.innerHTML=`<style>:host{display:grid;gap:16px;padding:12px}.field{display:grid;gap:6px;font-size:.9rem}select{box-sizing:border-box;width:100%;padding:11px;border:1px solid var(--divider-color);border-radius:10px;background:var(--card-background-color);color:var(--primary-text-color)}.toggle,.room-row{display:flex;align-items:center;gap:10px}.toggle input,.room-row input{width:22px;height:22px;flex:none}.visibility{display:grid;gap:9px}.visibility-head{display:flex;align-items:center;justify-content:space-between;gap:10px}.visibility-head strong{font-size:.9rem}.actions{display:flex;flex-wrap:wrap;gap:7px}.actions button{min-height:38px;border:1px solid var(--divider-color);border-radius:10px;padding:7px 11px;background:var(--card-background-color);color:var(--primary-text-color);cursor:pointer}.room-list{display:grid;gap:4px;max-height:300px;overflow:auto;border:1px solid var(--divider-color);border-radius:12px;padding:7px}.room-row{min-height:40px;border-radius:8px;padding:2px 6px}.room-row span{min-width:0;overflow:hidden;text-overflow:ellipsis;white-space:nowrap}.empty{color:var(--secondary-text-color);font-size:.85rem;padding:8px}</style><label class="field">Default Control4 room<select data-config-entity><option value="">Choose room</option>${rooms.map(state=>`<option value="${dpsEsc(state.entity_id)}" ${state.entity_id===this._config?.entity?"selected":""}>${dpsEsc(state.attributes.friendly_name||state.entity_id)}</option>`).join("")}</select></label><label class="toggle"><input data-show-selector type="checkbox" ${this._config?.show_room_selector!==false?"checked":""}>Room selector</label><section class="visibility"><div class="visibility-head"><strong>Rooms shown</strong><div class="actions"><button type="button" data-visibility-action="show">Show All</button><button type="button" data-visibility-action="hide">Hide All</button><button type="button" data-visibility-action="reset">Reset</button></div></div><div class="room-list">${rooms.length?rooms.map(room=>`<label class="room-row"><input type="checkbox" data-room="${dpsEsc(room.entity_id)}" ${hidden.has(room.entity_id)?"":"checked"}><span>${dpsEsc(room.attributes.friendly_name||room.entity_id)}</span></label>`).join(""):'<div class="empty">No DPS Control4 rooms discovered</div>'}</div></section>`;
    this.shadowRoot.querySelector("[data-config-entity]").onchange=event=>this.updateConfig({entity:event.target.value});
    this.shadowRoot.querySelector("[data-show-selector]").onchange=event=>this.updateConfig({show_room_selector:event.target.checked});
    this.shadowRoot.querySelectorAll("[data-room]").forEach(input=>input.onchange=event=>{const next=new Set(Array.isArray(this._config?.hidden_rooms)?this._config.hidden_rooms:[]);if(event.target.checked)next.delete(event.target.dataset.room);else next.add(event.target.dataset.room);this.updateConfig({hidden_rooms:[...next].sort()});});
    this.shadowRoot.querySelectorAll("[data-visibility-action]").forEach(button=>button.onclick=()=>{const action=button.dataset.visibilityAction;if(action==="reset")this.updateConfig({},true);else this.updateConfig({hidden_rooms:action==="hide"?rooms.map(room=>room.entity_id):[]});});
  }
}

class DPSControl4RoomCard extends HTMLElement {
  constructor(){
    super();
    this.attachShadow({mode:"open"});
    this._tab="";
    this._entity="";
    this._selectionResolved=false;
    this._mounted=false;
    this._relevantStateSignature="";
    this._renderCount=0;
    this._rootBuildCount=0;
    this._domPatchCount=0;
    this.shadowRoot.addEventListener("click",event=>this.handleClick(event));
    this.shadowRoot.addEventListener("change",event=>this.handleChange(event));
  }
  static getConfigElement(){return document.createElement("dps-control4-room-card-editor");}
  static getStubConfig(hass){const room=hass&&Object.values(hass.states).find(state=>state.attributes.control4_room_id);return{entity:room?.entity_id||"",show_room_selector:true};}
  setConfig(config){
    if(!config?.entity)throw new Error("Choose a DP-Solutions Control4 room");
    const changed=JSON.stringify(this.config||{})!==JSON.stringify(config);
    this.config={...config};
    if(changed){this._entity=config.entity;this._selectionResolved=false;this._tab="";this._relevantStateSignature="";if(this._hass)this.resolveRuntimeEntity();this.render();}
  }
  set hass(value){
    this._hass=value;
    if(!this.config)return;
    this.resolveRuntimeEntity();
    const signature=this.cardStateSignature();
    if(this._mounted&&signature===this._relevantStateSignature)return;
    this._relevantStateSignature=signature;
    this.render();
  }
  connectedCallback(){if(this._hass&&this.config&&!this._mounted)this.render();}
  getCardSize(){return 9;}
  getGridOptions(){return{columns:12,min_columns:6,rows:"auto"};}
  esc(value){return dpsEsc(value);}
  clean(value){const text=String(value??"").trim();return !text||/^\s*</.test(text)||/<\/?[a-z][^>]*>/i.test(text)?"":text;}
  currentEntity(){return this._entity||this.config.entity;}
  call(service,data={}){return this._hass.callService("media_player",service,{entity_id:this.currentEntity(),...data});}
  relatedRooms(){return dpsRelatedRooms(this._hass,this.config?.entity);}
  selectableRooms(){const hidden=new Set(Array.isArray(this.config?.hidden_rooms)?this.config.hidden_rooms:[]);return this.relatedRooms().filter(room=>!hidden.has(room.entity_id));}
  storageKey(){return`dps-control4-room-card:selected-room:${this.config.entity}`;}
  savedRoom(){try{return globalThis.localStorage?.getItem(this.storageKey())||"";}catch(_error){return"";}}
  saveRoom(entityId){try{globalThis.localStorage?.setItem(this.storageKey(),entityId);}catch(_error){}}
  availableKinds(attributes){
    const capabilities=attributes?.av_capabilities;
    return ["watch","listen"].filter(kind=>capabilities&&typeof capabilities[kind]==="boolean"?capabilities[kind]:this.inventory(attributes||{},kind).length>0);
  }
  preferredTab(state){const a=state?.attributes||{};const kinds=this.availableKinds(a);const kind=String(a.active_source_kind||a.selected_source_kind||"");return state?.state!=="off"&&kinds.includes(kind)?kind:(kinds[0]||"");}
  resolveRuntimeEntity(){
    if(!this.config||!this._hass)return;
    const rooms=this.selectableRooms();
    const allowed=new Set(rooms.map(room=>room.entity_id));
    const previous=this.currentEntity();
    const requested=this.config.show_room_selector===false?this.config.entity:(this._selectionResolved?previous:this.savedRoom());
    this._entity=this.config.show_room_selector===false?this.config.entity:allowed.has(requested)?requested:allowed.has(this.config.entity)?this.config.entity:(rooms[0]?.entity_id||this.config.entity);
    this._selectionResolved=true;
    if(previous!==this._entity)this._tab=this.preferredTab(this._hass.states?.[this._entity]);
  }
  selectRoom(entityId){
    if(this.config.show_room_selector===false||!this.selectableRooms().some(room=>room.entity_id===entityId))return;
    if(entityId!==this.currentEntity()){this._entity=entityId;this._tab=this.preferredTab(this._hass.states?.[entityId]);this._relevantStateSignature=this.cardStateSignature();this.saveRoom(entityId);this.render();}
  }
  cardStateSignature(){const rooms=this.selectableRooms();return JSON.stringify({entity:this.currentEntity(),room:this.relevantStateSignature(this._hass?.states?.[this.currentEntity()]),rooms:rooms.map(state=>[state.entity_id,state.attributes.friendly_name,state.attributes.control4_room_id,state.attributes.audio_session])});}
  inventory(attributes,kind){const direct=attributes[`${kind}_sources`];if(Array.isArray(direct))return direct;const nested=attributes.sources?.[kind];if(Array.isArray(nested))return nested;const catalog=attributes.source_inventory?.[kind];return Array.isArray(catalog)?catalog:[];}
  sourceId(source){return String(source.device_id??source.proxy_id??source.physical_source_id??"");}
  sourceIcon(source,kind){const role=String(source.classification||"");if(role==="media_service"||role==="favourite_group")return "mdi:radio";if(role==="receiver_service")return "mdi:speaker";return kind==="watch"?"mdi:video-input-hdmi":"mdi:music";}
  audioGroupPanel(attributes){
    const session=attributes.audio_session||{};
    if(!session.supported)return "";
    const rooms=this.relatedRooms();
    const memberIds=Array.isArray(session.member_room_ids)?session.member_room_ids:[];
    const members=new Set(memberIds.map(String));
    const active=!!session.session_id;
    const canReceive=(target,source)=>source.source_device_id==null||!Array.isArray(target.can_receive_source_ids)||target.can_receive_source_ids.includes(String(source.source_device_id));
    const choices=this.selectableRooms().filter(room=>room.entity_id!==this.currentEntity()&&room.attributes.audio_session?.supported&&(active?(!members.has(String(room.attributes.control4_room_id))&&canReceive(room.attributes.audio_session,session)):(!!room.attributes.audio_session.session_id&&canReceive(session,room.attributes.audio_session))));
    const selected=choices.some(room=>room.entity_id===this._groupSelection)?this._groupSelection:choices[0]?.entity_id;
    const memberRows=active?memberIds.map(id=>{
      const member=rooms.find(room=>String(room.attributes.control4_room_id)===String(id));
      return `<div class="audio-member"><ha-icon icon="mdi:speaker"></ha-icon><span>${this.esc(member?.attributes.friendly_name||`Room ${id}`)}</span>${member&&members.size>1?`<button data-group-action="leave" data-group-entity="${this.esc(member.entity_id)}" aria-label="Remove ${this.esc(member.attributes.friendly_name)} from audio group" ${this._groupBusy?"disabled":""}>${member.entity_id===this.currentEntity()?"Leave":"Remove"}</button>`:""}</div>`;
    }).join(""):"";
    return `<section class="side-panel audio-group" aria-label="Audio rooms"><style>.audio-group{margin-bottom:14px}.audio-group p{font-size:.8rem;line-height:1.5;color:var(--secondary-text-color)}.audio-member{display:flex;align-items:center;gap:8px;min-height:42px}.audio-member ha-icon{--mdc-icon-size:18px;color:var(--dps-accent)}.audio-member span{flex:1;font-size:.85rem}.audio-group button{border:1px solid var(--divider-color);border-radius:10px;background:var(--card-background-color);color:var(--primary-text-color);padding:9px;cursor:pointer;min-height:40px}.audio-add{display:flex;gap:8px;margin-top:10px}.audio-add select{min-width:0;flex:1;border:1px solid var(--divider-color);border-radius:10px;background:var(--card-background-color);padding:8px}.audio-group button:disabled{opacity:.5;cursor:wait}.audio-group .group-error{color:var(--error-color);font-size:.8rem}</style><div class="section-heading"><span>${active?"PLAYING IN":"JOIN AUDIO"}</span><ha-icon icon="mdi:speaker-multiple"></ha-icon></div>${memberRows}${choices.length?`<div class="audio-add"><select class="audio-room-selector" aria-label="${active?"Add audio room":"Join room audio"}" ${this._groupBusy?"disabled":""}>${choices.map(room=>`<option value="${this.esc(room.entity_id)}" ${room.entity_id===selected?"selected":""}>${this.esc(room.attributes.friendly_name||room.entity_id)}</option>`).join("")}</select><button data-group-action="${active?"add":"join"}" data-group-entity="${this.esc(selected)}" ${this._groupBusy?"disabled":""}>${this._groupBusy?"Working…":active?"Add room":"Join"}</button></div>`:!active?"<p>Start audio in another Digital Audio room to join it here.</p>":""}<p>${active?"Rooms share this audio stream. Leaving stops audio only in that room.":"Join an existing stream without restarting it."}</p>${this._groupError?`<div class="group-error" role="alert">${this.esc(this._groupError)}</div>`:""}</section>`;
  }
  async groupCommand(action,entity){
    if(this._groupBusy)return;
    if(!this.relatedRooms().some(room=>room.entity_id===entity))return;
    const current=this.currentEntity();
    this._groupBusy=true;this._groupError="";this.render();
    try{
      if(action==="leave")await this._hass.callService("media_player","unjoin",{entity_id:entity});
      else await this._hass.callService("media_player","join",{entity_id:action==="add"?current:entity,group_members:[action==="add"?entity:current]});
    }catch(error){this._groupError=String(error?.message||"Audio group could not be changed");}
    finally{this._groupBusy=false;this.render();}
  }
  sourceDisplayName(source){
    const name=this.clean(source?.friendly_name||source?.name)||"Source";
    if(/^sony playstation 5$/i.test(name))return "PS5";
    if(/^sky q 4k(?: uhd| main)?$/i.test(name))return "Sky Q 4K";
    return name;
  }
  activeSource(attributes,watch,listen){const id=String(attributes.active_source_id??attributes.selected_device_id??"");const kind=attributes.active_source_kind||attributes.selected_source_kind||"";const list=kind==="listen"?listen:kind==="watch"?watch:[...watch,...listen];return list.find(source=>this.sourceId(source)===id)||null;}
  activeName(attributes,activeSource){
    const favourite=this.clean(attributes.selected_favourite||attributes.station_name);
    const raw=this.clean(attributes.active_source_name||attributes.source||activeSource?.name);
    if((attributes.active_source_kind||attributes.selected_source_kind)==="listen"&&raw.toLowerCase()==="digital media")return favourite?`TuneIn · ${favourite}`:"TuneIn";
    return activeSource?this.sourceDisplayName(activeSource):(raw||"Control4 source");
  }
  remoteCommand(name){
    const entity=this.currentEntity();
    const attributes=this._hass.states[entity]?.attributes||{};
    const source=String(attributes.active_source_id??attributes.selected_device_id??"");
    const execute=()=>{
      const current=this._hass.states[entity]?.attributes||{};
      if(entity!==this.currentEntity()||source!==String(current.active_source_id??current.selected_device_id??""))return;
      if(!Array.isArray(current.available_controls)||!current.available_controls.includes(name))return;
      this._commandError="";
      if(attributes.resolved_control_adapter==="home_assistant_remote"&&attributes.mapped_remote_entity){
        let command={back:"menu",menu:"home",rewind:"skip_backward",fast_forward:"skip_forward"}[name]||name;
        if(name==="play_pause"){
          const media=this._hass.states[attributes.mapped_media_player];
          command=(media?.state||attributes.companion_playback_state)==="playing"?"pause":"play";
        }
        return this._hass.callService("remote","send_command",{entity_id:attributes.mapped_remote_entity,command:[command]});
      }
      return this._hass.callService("media_player","play_media",{entity_id:entity,media_content_type:"control4_remote",media_content_id:name});
    };
    // Keep channel digits in order, including repeated digits. A source or room
    // change cancels keys still waiting to be sent.
    const pending=(this._commandQueue?this._commandQueue.then(execute):Promise.resolve().then(execute)).catch(error=>{
      this._commandError=String(error?.message||"Command could not be sent");this.render();
    });
    this._commandQueue=pending;
    pending.then(()=>{if(this._commandQueue===pending)this._commandQueue=null;});
    return pending;
  }
  sourceSection(title,kind,sources,activeId,activeKind){
    const chips=sources.length?sources.map(source=>{const id=this.sourceId(source);const selected=activeKind===kind&&id===activeId;const label=this.sourceDisplayName(source);return`<button class="source-chip ${selected?"active":""}" data-key="source:${kind}:${this.esc(id)}" data-source-kind="${kind}" data-source="${this.esc(source.name)}" data-source-id="${this.esc(id)}" aria-pressed="${selected}" title="${this.esc(label)}"><ha-icon icon="${this.sourceIcon(source,kind)}"></ha-icon><span>${this.esc(label)}</span>${selected?'<ha-icon class="active-mark" icon="mdi:check-circle"></ha-icon>':""}</button>`;}).join(""):`<div class="empty-inventory">No ${title.toLowerCase()} sources available</div>`;
    return`<section class="source-section" data-kind="${kind}"><div class="source-grid ${kind}">${chips}</div></section>`;
  }
  controlButton(controls,name,icon,label,position=""){return controls.has(name)?`<button class="remote-button ${position}" data-key="command:${name}" data-command="${name}" aria-label="${label}" title="${label}"><ha-icon icon="${icon}"></ha-icon></button>`:"";}

  remoteKey(controls,name,label,icon="",extra=""){
    if(!controls.has(name))return "";
    return `<button class="remote-key ${extra}" data-key="command:${name}" data-command="${name}" aria-label="${this.esc(label)}" title="${this.esc(label)}">${icon?`<ha-icon icon="${icon}"></ha-icon>`:""}<span>${this.esc(label)}</span></button>`;
  }
  remotePanel(controls,profile){
    const key=(name,label,icon="",extra="")=>this.remoteKey(controls,name,label,icon,extra);
    const numeric=[1,2,3,4,5,6,7,8,9,0].filter(n=>controls.has(`digit_${n}`));
    const nav=["up","down","left","right","select"].some(command=>controls.has(command));
    if(!nav&&!numeric.length)return "";
    const letters=["", "", "ABC", "DEF", "GHI", "JKL", "MNO", "PQRS", "TUV", "WXYZ"];
    const digits=numeric.length?`<div class="number-pad" aria-label="Channel number keypad">${numeric.map(n=>`<button class="number-key ${n===0?"zero":""}" data-key="command:digit_${n}" data-command="digit_${n}" aria-label="Number ${n}"><strong>${n}</strong><small>${letters[n]}</small></button>`).join("")}</div>`:"";
    const pad=`<div class="clickpad" aria-label="Navigation">${key("up","Up","mdi:chevron-up","up direction")}${key("left","Left","mdi:chevron-left","left direction")}${key("select","OK","","select")}${key("right","Right","mdi:chevron-right","right direction")}${key("down","Down","mdi:chevron-down","down direction")}</div>`;
    const shortcuts=profile==="sky"?`${key("guide","Guide","mdi:television-guide")}${key("home","Home","mdi:home-outline")}${key("recordings","Recordings","mdi:movie-open-outline")}${key("info","Info","mdi:information-outline")}`:"";
    const backActions=`${key(controls.has("back")?"back":"menu","Back","mdi:arrow-u-left-top")}${profile!=="sky"?key("home","Home","mdi:television"):key("exit","Exit","mdi:close")}`;
    const transport=`${key("rewind",profile==="apple"?"Skip back":"Rewind","mdi:rewind")}${controls.has("play_pause")?key("play_pause","Play / Pause","mdi:play-pause","primary-key"):`${key("play","Play","mdi:play","primary-key")}${key("pause","Pause","mdi:pause")}`}${key("fast_forward",profile==="apple"?"Skip forward":"Fast forward","mdi:fast-forward")}`;
    const secondary=`${key("stop","Stop","mdi:stop")}${key("record","Record","mdi:record","record-key")}${key("previous","Previous","mdi:skip-previous")}${key("next","Next","mdi:skip-next")}`;
    const channels=controls.has("channel_up")||controls.has("channel_down")?`<div class="channel-rocker">${key("channel_down","Channel down","mdi:minus")}<span>CH</span>${key("channel_up","Channel up","mdi:plus")}</div>`:"";
    const pages=controls.has("page_up")||controls.has("page_down")?`<div class="page-keys">${key("page_down","Page down","mdi:chevron-double-down")}${key("page_up","Page up","mdi:chevron-double-up")}</div>`:"";
    const colours=["red","green","yellow","blue"].filter(c=>controls.has(c));
    return `<section class="handset ${profile}" aria-label="${profile==="sky"?"Sky remote":profile==="apple"?"Apple TV remote":"TV remote"}"><div class="handset-heading"><span class="remote-brand">${profile==="sky"?"sky":profile==="apple"?'<ha-icon icon="mdi:apple"></ha-icon> TV':"TV"}</span><span class="remote-ready">Remote control</span></div>${shortcuts?`<div class="remote-shortcuts">${shortcuts}</div>`:""}<div class="remote-columns ${digits?"has-keypad":""}"><div class="navigation-group">${pad}<div class="back-actions">${backActions}</div>${channels}${pages}</div>${digits}</div><div class="transport-keys">${transport}</div>${secondary?`<div class="secondary-keys">${secondary}</div>`:""}${colours.length?`<div class="colour-keys" aria-label="Coloured buttons">${colours.map(c=>key(c,c[0].toUpperCase()+c.slice(1),"",`colour-key ${c}`)).join("")}</div>`:""}${this._commandError?`<div class="command-error" role="alert">${this.esc(this._commandError)}</div>`:""}</section>`;
  }

  relevantStateSignature(state){
    if(!state)return "unavailable";
    const a=state.attributes||{};
    const keys=["friendly_name","av_capabilities","watch_sources","listen_sources","sources","source_inventory","active_source_id","selected_device_id","active_source_kind","selected_source_kind","selected_favourite","station_name","active_source_name","source","source_driver","available_controls","mapped_remote_entity","mapped_media_player","resolved_control_adapter","control_capability_reason","media_channel","media_title","media_series_title","media_season","media_episode","media_artist","media_album_name","media_album","media_app","companion_source","media_image_url","entity_picture","playback_state","companion_playback_state","favourites","volume_level","is_volume_muted","source_mapping_key","audio_session"];
    const relevant={state:state.state,attributes:{}};
    keys.forEach(key=>{if(Object.prototype.hasOwnProperty.call(a,key))relevant.attributes[key]=a[key];});
    return JSON.stringify(relevant);
  }

  handleClick(event){
    const element=event.target?.closest?.("button");
    if(!element||!this.shadowRoot.contains(element))return;
    if(element.dataset.groupAction){this.groupCommand(element.dataset.groupAction,element.dataset.groupEntity);return;}
    if(element.dataset.tab){this._tab=element.dataset.tab;this.render();return;}
    if(element.dataset.source){this.call("select_source",{source:`${element.dataset.sourceKind}::${element.dataset.source}`});return;}
    if(element.dataset.command){this.remoteCommand(element.dataset.command);return;}
    if(element.dataset.favourite){this.call("play_media",{media_content_type:"control4_favourite",media_content_id:element.dataset.favourite});return;}
    if(element.classList.contains("mute")){
      const a=this._hass.states[this.currentEntity()]?.attributes||{};
      this.call("volume_mute",{is_volume_muted:!a.is_volume_muted});
      return;
    }
    if(element.classList.contains("header-power"))this.call("turn_off");
  }

  handleChange(event){
    const element=event.target;
    if(element?.matches?.("select.audio-room-selector")){this._groupSelection=element.value;this.render();return;}
    if(element?.matches?.("select.room-selector")){this.selectRoom(element.value);return;}
    if(element?.matches?.("input[type='range']"))this.call("volume_set",{volume_level:Number(element.value)/100});
  }

  nodeKey(node){return node?.nodeType===1?node.getAttribute("data-key")||"":"";}
  sameNodeType(current,next){return current.nodeType===next.nodeType&&(current.nodeType!==1||current.tagName===next.tagName);}
  patchNode(current,next){
    if(!this.sameNodeType(current,next)){
      const replacement=next.cloneNode(true);
      current.replaceWith(replacement);
      this._domPatchCount++;
      return replacement;
    }
    if(current.nodeType===3||current.nodeType===8){
      if(current.nodeValue!==next.nodeValue){current.nodeValue=next.nodeValue;this._domPatchCount++;}
      return current;
    }
    Array.from(current.attributes).forEach(attribute=>{if(!(current.tagName==="DETAILS"&&attribute.name==="open")&&!next.hasAttribute(attribute.name)){current.removeAttribute(attribute.name);this._domPatchCount++;}});
    Array.from(next.attributes).forEach(attribute=>{if(current.getAttribute(attribute.name)!==attribute.value){current.setAttribute(attribute.name,attribute.value);this._domPatchCount++;}});
    if(current.tagName==="INPUT"&&current.value!==next.value){current.value=next.value;this._domPatchCount++;}
    if(current.tagName==="SELECT"&&current.value!==next.value){current.value=next.value;this._domPatchCount++;}
    this.patchChildren(current,next);
    return current;
  }
  patchChildren(current,next){
    const oldChildren=Array.from(current.childNodes);
    const used=new Set();
    let cursor=current.firstChild;
    Array.from(next.childNodes).forEach(nextChild=>{
      const key=this.nodeKey(nextChild);
      let match=null;
      if(key)match=oldChildren.find(child=>!used.has(child)&&this.nodeKey(child)===key&&this.sameNodeType(child,nextChild));
      if(!match&&cursor&&!used.has(cursor)&&!this.nodeKey(cursor)&&this.sameNodeType(cursor,nextChild))match=cursor;
      if(!match)match=oldChildren.find(child=>!used.has(child)&&!this.nodeKey(child)&&this.sameNodeType(child,nextChild));
      if(!match){
        match=nextChild.cloneNode(true);
        current.insertBefore(match,cursor);
        this._domPatchCount++;
      }else{
        used.add(match);
        if(match!==cursor){current.insertBefore(match,cursor);this._domPatchCount++;}
        match=this.patchNode(match,nextChild);
      }
      cursor=match.nextSibling;
    });
    oldChildren.forEach(child=>{if(!used.has(child)&&child.parentNode===current){child.remove();this._domPatchCount++;}});
  }
  applyMarkup(markup){
    this._lastMarkup=markup;
    const template=document.createElement("template");
    const morphSupported=template&&"content" in template;
    if(!this._mounted||!morphSupported){
      if(!this._mounted){this.shadowRoot.innerHTML=markup;this._mounted=true;this._rootBuildCount++;}
      return;
    }
    template.innerHTML=markup;
    const nextStyle=template.content.querySelector("style");
    const nextCard=template.content.querySelector("ha-card");
    const currentStyle=this.shadowRoot.querySelector("style");
    const currentCard=this.shadowRoot.querySelector("ha-card");
    if(currentStyle&&nextStyle)this.patchNode(currentStyle,nextStyle);
    else if(nextStyle)this.shadowRoot.prepend(nextStyle.cloneNode(true));
    if(currentCard&&nextCard)this.patchNode(currentCard,nextCard);
    else if(nextCard){this.shadowRoot.append(nextCard.cloneNode(true));this._rootBuildCount++;}
  }

  render(){
    if(!this._hass||!this.config)return;
    this._renderCount++;
    const state=this._hass.states[this.currentEntity()];
    if(!state){this.applyMarkup("<style>:host{display:block;width:100%}.unavailable{padding:22px}</style><ha-card><div class='unavailable'>Room unavailable</div></ha-card>");return;}
    const a=state.attributes;
    const powered=state.state!=="off"&&state.state!=="unavailable";
    const allWatch=this.inventory(a,"watch");
    const allListen=this.inventory(a,"listen");
    const watch=allWatch.filter(source=>source.visible_in_home_assistant!==false&&source.visible!==false);
    const listen=allListen.filter(source=>source.visible_in_home_assistant!==false&&source.visible!==false);
    const activeKind=String(a.active_source_kind||a.selected_source_kind||"");
    const activeId=String(a.active_source_id??a.selected_device_id??"");
    const activeSource=this.activeSource(a,allWatch,allListen);
    const activeName=this.activeName(a,activeSource);
    const availableKinds=this.availableKinds(a);
    const visibleKind=availableKinds.includes(this._tab)?this._tab:(availableKinds.includes(activeKind)?activeKind:(availableKinds[0]||""));
    this._tab=visibleKind;
    const sourceTabs=availableKinds.length>1?`<nav class="source-tabs" aria-label="Source type">${availableKinds.map(kind=>`<button class="source-tab ${visibleKind===kind?"active":""}" data-key="tab:${kind}" data-tab="${kind}" aria-pressed="${visibleKind===kind}">${kind.toUpperCase()} <span class="tab-count">${(kind==="watch"?watch:listen).length}</span></button>`).join("")}</nav>`:"";
    const visibleSources=visibleKind==="listen"?listen:watch;
    const controls=new Set(Array.isArray(a.available_controls)?a.available_controls:[]);
    const favourites=visibleKind==="listen"&&Array.isArray(a.favourites)?a.favourites:[];
    const groupPanel=visibleKind==="listen"?this.audioGroupPanel(a):"";
    const mappedRemote=this.clean(a.mapped_remote_entity);
    const mappedMedia=this.clean(a.mapped_media_player);
    const remoteAdapter=a.resolved_control_adapter==="home_assistant_remote";
    const nativeAdapter=a.resolved_control_adapter==="control4_native";
    const activeDriver=String(activeSource?.driver||a.source_driver||"").toLowerCase();
    const remoteMappingExpected=activeKind==="watch"&&activeDriver.replace(/[^a-z0-9]/g,"").includes("appletv");
    const hasNavigation=["up","down","left","right","select"].some(command=>controls.has(command));
    const mediaValues=[["Channel / station",a.media_channel||a.station_name],["Programme / title",a.media_title],["Series",a.media_series_title],["Episode",[a.media_season&&`Season ${a.media_season}`,a.media_episode].filter(Boolean).join(" · ")],["Artist",a.media_artist],["Album",a.media_album_name||a.media_album],["App",a.media_app||a.companion_source]].map(([label,value])=>[label,this.clean(value)]).filter(([,value])=>value&&value!==activeName);
    const image=this.clean(a.media_image_url||a.entity_picture);
    const playback=this.clean(a.playback_state||a.companion_playback_state||state.state);
    const metadata=mediaValues.length?mediaValues.slice(0,5).map(([label,value])=>`<div class="metadata-row"><span>${label}</span><strong>${this.esc(value)}</strong></div>`).join(""):`<div class="metadata-empty">No programme metadata is available for this source.</div>`;
    const profile=controls.has("guide")||controls.has("digit_0")?"sky":remoteMappingExpected||(remoteAdapter&&activeName.toLowerCase().replace(/[^a-z0-9]/g,"").includes("appletv"))?"apple":"generic";
    const watching=powered&&activeKind==="watch"&&visibleKind==="watch";
    const handset=this.remotePanel(controls,profile);
    const dpad=handset||`<div class="control-status ${remoteMappingExpected?"needs-mapping":""}"><ha-icon icon="mdi:remote-off"></ha-icon><div><strong>${remoteMappingExpected?"Remote mapping unavailable":"Source status"}</strong><span>${remoteMappingExpected?"Choose the Apple TV remote in the integration's source settings.":"Remote controls are unavailable for this source."}</span></div></div>`;
    const favouritePanel=favourites.length?`<section class="side-panel favourites"><div class="section-heading"><span>FAVOURITES</span><span class="count">${favourites.length}</span></div><div class="favourite-grid">${favourites.map(favourite=>{const selected=String(a.selected_favourite||"")===String(favourite.name||"");return`<button class="favourite-chip ${selected?"active":""}" data-key="favourite:${this.esc(favourite.id)}" data-favourite="${this.esc(favourite.id)}" aria-pressed="${selected}" title="${this.esc(favourite.name)}"><ha-icon icon="mdi:star"></ha-icon><span>${this.esc(favourite.name)}</span></button>`;}).join("")}</div></section>`:"";
    const mappingPanel=`<section class="side-panel source-details"><div class="section-heading"><span>ACTIVE SOURCE</span></div><strong>${powered?this.esc(activeName):"Room off"}</strong><dl><div><dt>Control</dt><dd>${this.esc(remoteAdapter?"HA remote":nativeAdapter?"Control4":"Status only")}</dd></div>${mappedMedia?`<div><dt>Media</dt><dd>${this.esc(mappedMedia)}</dd></div>`:""}${mappedRemote?`<div><dt>Remote</dt><dd>${this.esc(mappedRemote)}</dd></div>`:""}</dl></section>`;
    const status=powered?`<div class="status-dot on"></div><span>${this.esc(playback||"On")}</span>`:`<div class="status-dot"></div><span>Room off</span>`;
    const shownRooms=this.selectableRooms();
    const roomSelector=this.config.show_room_selector===false?`<div class="room-name">${this.esc(a.friendly_name||state.entity_id)}</div>`:`<label class="room-picker"><span>Room</span><select class="room-selector" data-key="room-selector" aria-label="Room" ${shownRooms.length?"":"disabled"}>${shownRooms.length?shownRooms.map(room=>`<option value="${this.esc(room.entity_id)}" ${room.entity_id===this.currentEntity()?"selected":""}>${this.esc(room.attributes.friendly_name||room.entity_id)}</option>`).join(""):'<option value="">No rooms shown</option>'}</select></label>`;
    const sourceDeck=visibleKind?this.sourceSection(visibleKind.toUpperCase(),visibleKind,visibleSources,activeId,activeKind):'<div class="empty-inventory">No AV sources discovered for this room. Refresh AV rooms in Control4.</div>';
    const sourcePicker=watching?`<details class="source-picker" data-key="sources:${this.currentEntity()}:${visibleKind}"><summary><ha-icon icon="${profile==="apple"?"mdi:apple":"mdi:television"}"></ha-icon><strong>${this.esc(activeName)}</strong><span>Change source</span><ha-icon class="expand-icon" icon="mdi:chevron-down"></ha-icon></summary>${sourceDeck}</details>`:sourceDeck;
    const viewingTitle=this.clean(a.media_series_title)||this.clean(a.media_title)||activeName;
    const viewingSubtitle=[this.clean(a.media_channel||a.station_name),this.clean(a.media_app)].filter((v,i,all)=>v&&v!==viewingTitle&&all.indexOf(v)===i).join(" · ");
    const viewingNow=`<div class="viewing-now">${image?`<img src="${this.esc(image)}" alt="">`:""}<div><span>NOW WATCHING</span><strong>${this.esc(viewingTitle)}</strong>${viewingSubtitle?`<small>${this.esc(viewingSubtitle)}</small>`:""}</div></div>`;
    this.applyMarkup(`<style>
      :host{--dps-accent:var(--primary-color,#24a8df);--dps-panel:color-mix(in srgb,var(--card-background-color) 91%,var(--dps-accent));container-type:inline-size;display:block;width:100%;min-width:0}ha-card{box-sizing:border-box;width:100%;overflow:hidden;border:1px solid color-mix(in srgb,var(--divider-color) 72%,var(--dps-accent));border-radius:24px;padding:22px;background:linear-gradient(145deg,var(--ha-card-background,var(--card-background-color)),var(--dps-panel) 150%);color:var(--primary-text-color);box-shadow:0 14px 38px rgba(0,0,0,.14)}button,select{font:inherit;color:inherit;-webkit-tap-highlight-color:transparent}.card-header{display:flex;align-items:center;gap:14px;margin-bottom:16px}.room-heading{min-width:0;flex:1}.room-name{font-size:1.5rem;font-weight:780;letter-spacing:-.025em}.room-picker{display:grid;max-width:390px;gap:5px}.room-picker>span{color:var(--secondary-text-color);font-size:.69rem;font-weight:850;letter-spacing:.12em;text-transform:uppercase}.room-selector{box-sizing:border-box;width:100%;min-height:46px;border:1px solid color-mix(in srgb,var(--divider-color) 72%,var(--dps-accent));border-radius:13px;padding:0 40px 0 13px;background:var(--card-background-color);font-size:1.05rem;font-weight:720;cursor:pointer}.room-status{display:flex;align-items:center;gap:7px;margin-top:6px;color:var(--secondary-text-color);font-size:.82rem;text-transform:capitalize}.status-dot{width:8px;height:8px;border-radius:50%;background:var(--disabled-text-color)}.status-dot.on{background:#39b66a;box-shadow:0 0 0 4px color-mix(in srgb,#39b66a 17%,transparent)}.header-power{display:grid;place-items:center;width:46px;height:46px;flex:none;border:1px solid color-mix(in srgb,var(--error-color,#db4437) 36%,var(--divider-color));border-radius:50%;background:var(--card-background-color);color:var(--error-color,#db4437);cursor:pointer}.source-deck{width:100%;margin-bottom:18px}.source-tabs{display:flex;gap:6px;margin-bottom:10px;padding:4px;border-radius:14px;background:color-mix(in srgb,var(--secondary-background-color) 88%,transparent)}.source-tab{display:flex;justify-content:center;align-items:center;gap:8px;min-width:0;flex:1;border:0;border-radius:11px;padding:10px 14px;background:transparent;color:var(--secondary-text-color);font-size:.75rem;font-weight:850;letter-spacing:.1em;cursor:pointer}.source-tab.active{background:var(--card-background-color);color:var(--dps-accent);box-shadow:0 3px 10px rgba(0,0,0,.09)}.tab-count{display:grid;place-items:center;min-width:20px;height:20px;padding:0 5px;border-radius:999px;background:var(--secondary-background-color);font-size:.67rem;letter-spacing:0}.source-section{padding:14px;border:1px solid color-mix(in srgb,var(--divider-color) 78%,transparent);border-radius:17px;background:color-mix(in srgb,var(--card-background-color) 72%,transparent)}.source-grid{display:grid;grid-template-columns:repeat(auto-fit,minmax(145px,1fr));gap:9px;overflow:visible}.source-grid.listen{grid-template-columns:repeat(auto-fit,minmax(165px,1fr))}.source-chip{box-sizing:border-box;display:flex;min-width:0;align-items:center;gap:8px;border:1px solid var(--divider-color);border-radius:13px;padding:11px 12px;background:color-mix(in srgb,var(--card-background-color) 85%,transparent);cursor:pointer;text-align:left;box-shadow:0 2px 7px rgba(0,0,0,.04)}.source-chip span,.favourite-chip span{min-width:0;overflow:hidden;text-overflow:ellipsis;white-space:nowrap}.source-chip ha-icon{flex:none;--mdc-icon-size:18px;color:var(--dps-accent)}.source-chip .active-mark{margin-left:auto;color:currentColor}.source-chip.active{border-color:var(--dps-accent);background:linear-gradient(135deg,var(--dps-accent),color-mix(in srgb,var(--dps-accent) 78%,#2459b7));color:#fff;box-shadow:0 6px 16px color-mix(in srgb,var(--dps-accent) 32%,transparent)}.source-chip.active ha-icon{color:#fff}.empty-inventory{grid-column:1/-1;color:var(--secondary-text-color);font-size:.86rem}.lower-grid{display:grid;grid-template-columns:minmax(0,2fr) minmax(240px,1fr);gap:18px;align-items:start}.primary-column,.secondary-column{min-width:0}.secondary-column{display:grid;gap:12px}.media-panel,.side-panel{overflow:hidden;border:1px solid color-mix(in srgb,var(--divider-color) 72%,transparent);border-radius:19px;background:var(--card-background-color)}.media-hero{position:relative;display:grid;grid-template-columns:${image?"104px minmax(0,1fr)":"minmax(0,1fr)"};gap:16px;align-items:center;min-height:104px;padding:17px;background:linear-gradient(120deg,color-mix(in srgb,var(--dps-accent) 18%,transparent),var(--secondary-background-color))}.artwork{width:104px;height:104px;border-radius:15px;object-fit:cover;box-shadow:0 7px 20px rgba(0,0,0,.22)}.media-copy{min-width:0}.eyebrow{font-size:.64rem;font-weight:850;letter-spacing:.14em;color:var(--secondary-text-color)}.active-source{margin-top:3px;font-size:1.25rem;font-weight:780;color:var(--dps-accent);overflow:hidden;text-overflow:ellipsis;white-space:nowrap}.playback{margin-top:5px;color:var(--secondary-text-color);font-size:.82rem;text-transform:capitalize}.metadata{display:grid;gap:8px;padding:15px 17px}.metadata-row{display:grid;grid-template-columns:112px minmax(0,1fr);gap:11px;align-items:start;font-size:.84rem}.metadata-row span{color:var(--secondary-text-color)}.metadata-row strong{font-weight:620;overflow-wrap:anywhere}.metadata-empty{color:var(--secondary-text-color);font-size:.84rem}.remote-wrap{margin-top:13px;padding:16px;border-radius:19px;background:color-mix(in srgb,var(--secondary-background-color) 80%,transparent)}.remote-title{display:flex;justify-content:space-between;gap:12px;align-items:baseline;margin-bottom:13px;font-size:.68rem;font-weight:850;letter-spacing:.12em}.remote-title small{min-width:0;color:var(--secondary-text-color);font-weight:500;letter-spacing:0;overflow:hidden;text-overflow:ellipsis;white-space:nowrap}.dpad{position:relative;width:190px;height:190px;margin:auto;border-radius:50%;background:linear-gradient(145deg,color-mix(in srgb,var(--secondary-background-color) 76%,white),var(--secondary-background-color));box-shadow:inset 0 0 0 1px var(--divider-color),0 9px 25px rgba(0,0,0,.12)}.remote-button{display:grid;place-items:center;width:45px;height:45px;border:1px solid color-mix(in srgb,var(--divider-color) 82%,transparent);border-radius:50%;background:var(--card-background-color);cursor:pointer}.remote-button ha-icon{--mdc-icon-size:27px}.dpad .remote-button{position:absolute;width:58px;height:58px;border:0;background:transparent}.dpad .up{top:5px;left:66px}.dpad .down{bottom:5px;left:66px}.dpad .left{left:5px;top:66px}.dpad .right{right:5px;top:66px}.dpad .select{left:66px;top:66px;background:var(--card-background-color);box-shadow:0 3px 13px rgba(0,0,0,.17),inset 0 0 0 2px color-mix(in srgb,var(--dps-accent) 58%,transparent);font-weight:800}.remote-actions,.channel-actions{display:flex;justify-content:center;align-items:center;gap:20px;margin-top:12px}.channel-actions{gap:10px}.channel-actions span{font-size:.64rem;font-weight:850;letter-spacing:.12em;color:var(--secondary-text-color)}.control-status{display:flex;align-items:flex-start;gap:11px;margin-top:13px;padding:14px;border-radius:15px;background:var(--secondary-background-color)}.control-status.needs-mapping{background:color-mix(in srgb,var(--warning-color,#ff9800) 13%,transparent)}.control-status ha-icon{flex:none;color:var(--secondary-text-color)}.control-status strong,.control-status span{display:block}.control-status span{margin-top:3px;color:var(--secondary-text-color);font-size:.82rem;line-height:1.35}.side-panel{padding:15px}.section-heading{display:flex;align-items:center;gap:8px;margin-bottom:11px;color:var(--secondary-text-color);font-size:.69rem;font-weight:850;letter-spacing:.13em}.count{display:grid;place-items:center;min-width:19px;height:19px;padding:0 4px;border-radius:999px;background:var(--secondary-background-color);font-size:.66rem;letter-spacing:0}.favourite-grid{display:grid;gap:8px}.favourite-chip{display:flex;align-items:center;gap:8px;min-width:0;width:100%;border:1px solid var(--divider-color);border-radius:12px;padding:10px;background:color-mix(in srgb,var(--card-background-color) 85%,transparent);cursor:pointer;text-align:left}.favourite-chip ha-icon{flex:none;--mdc-icon-size:18px;color:#e2a91f}.favourite-chip.active{border-color:var(--dps-accent);background:color-mix(in srgb,var(--dps-accent) 15%,var(--card-background-color))}.source-details>strong{display:block;overflow:hidden;text-overflow:ellipsis;white-space:nowrap}.source-details dl{display:grid;gap:8px;margin:12px 0 0}.source-details dl div{min-width:0}.source-details dt{color:var(--secondary-text-color);font-size:.68rem;text-transform:uppercase;letter-spacing:.08em}.source-details dd{margin:2px 0 0;overflow:hidden;color:var(--secondary-text-color);font-size:.78rem;text-overflow:ellipsis;white-space:nowrap}.footer{display:grid;grid-template-columns:auto minmax(120px,1fr) auto auto;align-items:center;gap:10px;margin-top:18px;padding:10px 14px;border-radius:16px;background:color-mix(in srgb,var(--secondary-background-color) 82%,transparent)}.footer input{min-width:0;width:100%;accent-color:var(--dps-accent)}.volume-value{min-width:40px;text-align:right;color:var(--secondary-text-color);font-size:.82rem;font-variant-numeric:tabular-nums}.footer-button{display:grid;place-items:center;width:38px;height:38px;border:1px solid var(--divider-color);border-radius:50%;background:var(--card-background-color);cursor:pointer}.unavailable{padding:22px}
      @container (max-width:760px){ha-card{padding:17px;border-radius:20px}.lower-grid{grid-template-columns:1fr}.source-grid,.source-grid.listen{grid-template-columns:repeat(auto-fit,minmax(135px,1fr))}.secondary-column{grid-template-columns:repeat(auto-fit,minmax(220px,1fr))}.footer{grid-template-columns:auto minmax(80px,1fr) auto auto}}
      @container (max-width:440px){ha-card{padding:13px;border-radius:17px}.card-header{align-items:flex-end;flex-wrap:wrap}.room-heading{flex-basis:calc(100% - 60px)}.room-picker{max-width:none}.room-selector{min-height:48px;font-size:1rem}.source-section{padding:10px}.source-grid,.source-grid.listen{grid-template-columns:repeat(2,minmax(0,1fr))}.source-chip{padding:9px 10px}.source-tab{padding:9px 8px}.media-hero{grid-template-columns:${image?"78px minmax(0,1fr)":"minmax(0,1fr)"};padding:13px}.artwork{width:78px;height:78px}.metadata-row{grid-template-columns:1fr;gap:2px}.remote-title{display:block}.remote-title small{display:block;margin-top:4px}.dpad{width:180px;height:180px}.dpad .up,.dpad .down,.dpad .select{left:61px}.dpad .left,.dpad .right,.dpad .select{top:61px}.dpad .down{top:auto}.secondary-column{grid-template-columns:1fr}.footer{padding:10px;gap:7px}.volume-value{display:none}}
      @media(max-width:760px){.lower-grid{grid-template-columns:1fr}}

      button{touch-action:manipulation}button:focus-visible,summary:focus-visible{outline:3px solid var(--dps-accent);outline-offset:3px}.source-picker{border:1px solid var(--divider-color);border-radius:15px;background:var(--card-background-color);overflow:hidden}.source-picker summary{display:flex;align-items:center;gap:10px;list-style:none;padding:12px 14px;cursor:pointer;min-height:24px}.source-picker summary::-webkit-details-marker{display:none}.source-picker summary strong{flex:1;min-width:0;overflow:hidden;text-overflow:ellipsis;white-space:nowrap}.source-picker summary>span{font-size:.76rem;color:var(--secondary-text-color)}.source-picker .source-section{border:0;border-top:1px solid var(--divider-color);border-radius:0}.source-picker[open] .expand-icon{transform:rotate(180deg)}.watching .source-deck{margin-bottom:12px}.watching .card-header{margin-bottom:12px}.viewing-now{display:flex;align-items:center;gap:12px;padding:3px 4px 14px}.viewing-now img{width:52px;height:52px;border-radius:10px;object-fit:cover}.viewing-now>div{min-width:0;display:grid;gap:3px}.viewing-now span{font-size:.58rem;letter-spacing:.15em;font-weight:800;color:var(--secondary-text-color)}.viewing-now strong{font-size:1.03rem;font-weight:720;line-height:1.3}.viewing-now small{font-size:.77rem;color:var(--secondary-text-color)}.handset{--key-bg:#303541;--key-line:#4a505e;color:#f5f6fa;background:linear-gradient(155deg,#242935,#141820);border:1px solid #414857;border-radius:26px;padding:20px;box-shadow:inset 0 1px 0 #ffffff14,0 9px 24px #0002}.handset-heading{display:flex;align-items:center;justify-content:space-between;gap:12px;margin-bottom:18px}.remote-brand{display:flex;align-items:center;font-size:1.5rem;font-weight:750;letter-spacing:-.05em}.sky .remote-brand{font-size:2rem;font-weight:850;font-style:italic;background:linear-gradient(90deg,#ffb45b,#ef73cd,#92aaff);color:transparent;background-clip:text}.remote-ready{font-size:.61rem;letter-spacing:.14em;text-transform:uppercase;color:#b5bdcc}.remote-key,.number-key{font:inherit;box-sizing:border-box;color:inherit;border:1px solid var(--key-line);background:linear-gradient(155deg,#363c49,#292f3a);border-radius:13px;min-width:0;min-height:48px;cursor:pointer;display:flex;align-items:center;justify-content:center;gap:6px;box-shadow:0 3px 0 #0c1018, inset 0 1px 0 #ffffff09;transition:background .12s,transform .08s;user-select:none}.remote-key:active,.number-key:active{background:#4a5470;transform:translateY(2px);box-shadow:inset 0 1px 5px #0005}.remote-key ha-icon{--mdc-icon-size:23px;flex:none}.remote-key span{font-size:.7rem;font-weight:650}.remote-shortcuts{display:grid;grid-template-columns:repeat(4,minmax(0,1fr));gap:8px;margin-bottom:20px}.remote-shortcuts .remote-key{flex-direction:column;gap:5px;min-height:60px}.remote-shortcuts span{font-size:.63rem}.remote-columns{display:grid;grid-template-columns:1fr;gap:18px;align-items:start}.remote-columns.has-keypad{grid-template-columns:minmax(0,1fr) minmax(0,.94fr)}.navigation-group{min-width:0}.clickpad{position:relative;width:min(100%,196px);aspect-ratio:1;margin:0 auto;border-radius:50%;background:linear-gradient(145deg,#3d4555,#292f3b);border:1px solid #535c70;box-shadow:inset 0 1px 2px #ffffff1a,0 7px 15px #0003}.clickpad .remote-key{position:absolute;width:31%;min-height:0;aspect-ratio:1;border:0;background:transparent;box-shadow:none;border-radius:50%}.clickpad .direction span{display:none}.clickpad .up{top:2%;left:34.5%}.clickpad .down{bottom:2%;left:34.5%}.clickpad .left{left:2%;top:34.5%}.clickpad .right{right:2%;top:34.5%}.clickpad .select{top:34.5%;left:34.5%;background:linear-gradient(150deg,#f8faff,#cdd5e4);color:#202734;box-shadow:0 3px 8px #0005,inset 0 1px 0 white}.clickpad .select span{font-size:.95rem;font-weight:800}.clickpad .direction:active{background:#56637a}.back-actions{display:flex;justify-content:center;gap:10px;margin-top:14px}.back-actions .remote-key{flex:1;max-width:105px}.channel-rocker{display:flex;align-items:center;gap:8px;margin-top:12px}.channel-rocker .remote-key{flex:1;min-height:42px}.channel-rocker .remote-key span{display:none}.channel-rocker>span{font-size:.62rem;font-weight:800;color:#b5bdcc}.page-keys{display:flex;gap:8px;margin-top:10px}.page-keys .remote-key{flex:1;min-height:38px}.page-keys .remote-key span{font-size:.56rem}.page-keys ha-icon{--mdc-icon-size:18px}.number-pad{display:grid;grid-template-columns:repeat(3,minmax(0,1fr));gap:10px 8px;padding-top:1px}.number-key{flex-direction:column;gap:2px;min-height:54px;border-radius:15px}.number-key strong{font-size:1.3rem;line-height:1;font-weight:650;font-variant-numeric:tabular-nums}.number-key small{font-size:.43rem;letter-spacing:.13em;color:#b5bdcc;min-height:.5rem}.number-key.zero{grid-column:2}.transport-keys,.secondary-keys{display:flex;gap:9px;justify-content:center;margin-top:18px}.transport-keys .remote-key{flex:1;min-height:52px}.transport-keys .remote-key span{display:none}.transport-keys .primary-key{background:linear-gradient(150deg,#e8efff,#c5d2eb);color:#1d283b;border-color:#d7e3fc}.secondary-keys{margin-top:11px}.secondary-keys .remote-key{flex:1;min-height:40px;max-width:100px}.secondary-keys .remote-key span{display:none}.record-key ha-icon{color:#ff6678}.colour-keys{display:grid;grid-template-columns:repeat(4,1fr);gap:12px;margin-top:18px}.colour-key{position:relative;min-height:35px;border-radius:99px;border-color:#ffffff24}.colour-key span{font-size:.6rem}.colour-key.red{background:#a82d44}.colour-key.green{background:#27764a}.colour-key.yellow{background:#ad831f;color:#fff}.colour-key.blue{background:#2c5c9f}.handset.apple{max-width:310px;margin:auto;background:linear-gradient(150deg,#3b414c,#242933);padding:22px 26px;border-radius:30px}.apple .clickpad{width:min(100%,226px);background:linear-gradient(145deg,#1e232d,#10141c);border-color:#555e70}.apple .clickpad .select{background:linear-gradient(150deg,#39414f,#292f3c);color:#f5f6fa;border:1px solid #5a6477}.apple .back-actions{margin-top:22px}.apple .back-actions .remote-key{border-radius:50%;min-height:58px;width:58px;flex:none}.apple .back-actions .remote-key span{display:none}.apple .transport-keys .remote-key{border-radius:50%;min-height:55px;flex:1}.apple .secondary-keys{display:none}.command-error{font-size:.8rem;line-height:1.4;color:#ffb3bc;margin-top:14px}.viewing-layout{max-width:720px;margin:auto}.watching .footer{margin-top:14px}.handset:empty,.transport-keys:empty,.secondary-keys:empty{display:none}
      @container(max-width:390px){.handset{padding:14px;border-radius:21px}.remote-shortcuts{gap:5px}.remote-shortcuts .remote-key{min-height:52px}.remote-shortcuts .remote-key span{font-size:.53rem}.remote-columns.has-keypad{gap:12px}.number-pad{gap:8px 6px}.number-key{min-height:46px;border-radius:12px}.number-key strong{font-size:1.1rem}.remote-key span{font-size:.58rem}.back-actions{gap:6px}.back-actions .remote-key{min-height:42px}.page-keys .remote-key span{display:none}.colour-keys{gap:8px}.handset.apple{padding:20px;max-width:290px}.source-picker summary>span{font-size:.65rem}}
    </style><ha-card class="${watching?"watching":"listening"}"><header class="card-header"><div class="room-heading">${roomSelector}<div class="room-status">${status}</div></div><button class="header-power" data-key="room-power" aria-label="Room off" title="Room off"><ha-icon icon="mdi:power"></ha-icon></button></header><section class="source-deck">${sourceTabs}${sourcePicker}</section>${watching?`<div class="viewing-layout">${viewingNow}${dpad}</div>`:`<div class="lower-grid"><div class="primary-column"><section class="media-panel"><div class="media-hero">${image?`<img class="artwork" src="${this.esc(image)}" alt="">`:""}<div class="media-copy"><div class="eyebrow">${powered?"NOW PLAYING":"ROOM OFF"}</div><div class="active-source">${powered?this.esc(activeName):"Ready to play"}</div><div class="playback">${powered?this.esc(playback):"Select any source to start"}</div></div></div>${powered?`<div class="metadata">${metadata}</div>`:""}</section>${powered?dpad:""}</div><aside class="secondary-column">${groupPanel}${favouritePanel}${mappingPanel}</aside></div>`}<footer class="footer"><ha-icon icon="mdi:volume-low"></ha-icon><input type="range" min="0" max="100" value="${Math.round((a.volume_level??0)*100)}" aria-label="Volume"><span class="volume-value">${Math.round((a.volume_level??0)*100)}%</span><button class="footer-button mute" data-key="mute" aria-label="Mute" title="Mute"><ha-icon icon="${a.is_volume_muted?"mdi:volume-off":"mdi:volume-high"}"></ha-icon></button></footer><div class="mapping-data" hidden data-mapping-key="${this.esc(a.source_mapping_key||"")}" data-media-player="${this.esc(mappedMedia)}" data-remote="${this.esc(mappedRemote)}" data-controls="${this.esc([...controls].join(","))}"></div></ha-card>`);
  }
}
customElements.define("dps-control4-room-card-editor",DPSControl4RoomCardEditor);
customElements.define("dps-control4-room-card",DPSControl4RoomCard);
window.customCards=window.customCards||[];
window.customCards.push({type:"dps-control4-room-card",name:"DP-Solutions Control4 Room",description:"Responsive whole-room media control panel",version:"0.13.0"});
if(typeof module!=="undefined")module.exports={DPSControl4RoomCard,DPSControl4RoomCardEditor};
