"""Grouping dispatch must remain scoped to one Control4 bridge."""
import ast
import asyncio
from pathlib import Path
from types import SimpleNamespace

import pytest


def player():
    tree = ast.parse((Path(__file__).parents[1] / 'custom_components/dps_control4/media_player.py').read_text())
    cls = next(node for node in tree.body if isinstance(node, ast.ClassDef))
    cls.bases = []
    names = {'_group_entity', 'group_members', 'async_join_players', 'async_unjoin_player'}
    cls.body = [node for node in cls.body if isinstance(node, (ast.FunctionDef, ast.AsyncFunctionDef)) and node.name in names]
    registry = {'media_player.garage': SimpleNamespace(config_entry_id='bridge'),
                'media_player.garden': SimpleNamespace(config_entry_id='bridge'),
                'media_player.foreign': SimpleNamespace(config_entry_id='other')}
    ids = {'1_media_player':'media_player.garage', '2_media_player':'media_player.garden', '3_media_player':'media_player.foreign'}
    er = SimpleNamespace(async_get=lambda hass: SimpleNamespace(async_get=registry.get,
                         async_get_entity_id=lambda domain, platform, unique: ids.get(unique)))
    namespace = {'er':er, 'DOMAIN':'dps_control4'}
    exec(compile(ast.Module(body=[cls], type_ignores=[]), '<grouping>', 'exec'), namespace)
    current = namespace[cls.name]()
    calls = []

    async def command(room_id, command, **data):
        calls.append((room_id, command, data))

    async def refresh():
        calls.append('refresh')

    current.hass = object()
    current.room_id = '1'
    current.room = {'audio_session': {'supported':True, 'session_id':'7', 'member_room_ids':['1','2','3']}}
    current.coordinator = SimpleNamespace(entry_id='bridge', room_ids=['1','2','3'],
        room_state=lambda room_id: {'audio_session': {'supported':True}},
        client=SimpleNamespace(command=command), async_request_refresh=refresh)
    return current, calls


def test_join_leave_and_membership_use_same_bridge_only():
    current, calls = player()
    assert current.group_members == ['media_player.garage', 'media_player.garden']
    asyncio.run(current.async_join_players(['media_player.garden', 'media_player.garden']))
    assert calls == [('2','audio_join',{'source_room_id':'1'}), 'refresh']
    calls.clear()
    asyncio.run(current.async_unjoin_player())
    assert calls == [('1','audio_leave',{}), 'refresh']


def test_validate_entire_group_before_dispatch_and_require_existing_stream():
    current, calls = player()
    with pytest.raises(ValueError):
        asyncio.run(current.async_join_players(['media_player.garden','media_player.foreign']))
    assert not calls
    current.room = {'audio_session': {'supported':True}}
    with pytest.raises(ValueError):
        asyncio.run(current.async_join_players(['media_player.garden']))
    assert not calls


def test_join_rejects_room_without_physical_source_route():
    current, calls = player()
    current.room['audio_session']['source_device_id'] = 500
    current.coordinator.room_state = lambda room_id: {
        'audio_session': {'supported': True, 'can_receive_source_ids': ['600']}}
    with pytest.raises(ValueError):
        asyncio.run(current.async_join_players(['media_player.garden']))
    assert not calls
    current.coordinator.room_state = lambda room_id: {
        'audio_session': {'supported': True, 'can_receive_source_ids': ['500']}}
    asyncio.run(current.async_join_players(['media_player.garden']))
    assert calls == [('2', 'audio_join', {'source_room_id': '1'}), 'refresh']
