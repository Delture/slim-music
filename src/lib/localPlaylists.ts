// 本机播放列表缓存：与 player.queue（当前播放队列）完全独立；变更操作直接就地更新，免二次全量拉取。
import { reactive } from 'vue';
import { api } from './api';
import type { LocalPlaylist, Track } from './types';

export const localPl = reactive({
  lists: [] as LocalPlaylist[],
  loaded: false,
});

function upsertList(pl: LocalPlaylist) {
  const i = localPl.lists.findIndex((x) => x.id === pl.id);
  if (i >= 0) localPl.lists[i] = pl;
  else localPl.lists.push(pl);
  localPl.loaded = true;
}

export async function refreshLocalPlaylists() {
  localPl.lists = await api.localPlaylistsList();
  localPl.loaded = true;
}

export async function createLocalPlaylist(name: string) {
  const pl = await api.localPlaylistCreate(name);
  upsertList(pl);
  return pl;
}

export async function renameLocalPlaylist(id: string, name: string) {
  const pl = await api.localPlaylistRename(id, name);
  upsertList(pl);
}

export async function deleteLocalPlaylist(id: string) {
  await api.localPlaylistDelete(id);
  localPl.lists = localPl.lists.filter((x) => x.id !== id);
}

export async function addTrackToLocal(id: string, track: Track) {
  const pl = await api.localPlaylistAddTrack(id, track);
  upsertList(pl);
}

export async function removeTrackFromLocal(id: string, trackId: string, index?: number) {
  const pl = await api.localPlaylistRemoveTrack(id, trackId, index);
  upsertList(pl);
}

export async function moveLocalTrack(id: string, from: number, to: number) {
  const pl = await api.localPlaylistMoveTrack(id, from, to);
  upsertList(pl);
  return pl;
}
