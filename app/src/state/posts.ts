// 앨범 게시물 (홈 피드) — 화면을 옮겨 다녀도 그대로 유지
import { create } from 'zustand';
import * as api from '../lib/api';
import type { ActivityEvent, Post } from '../lib/types';

const PAGE = 8;

interface PostsState {
  albumId: string | null;
  list: string[];                 // 홈에 보이는 순서 (새로 올린 것부터 · 날짜로 볼 때는 최근에 찍은 것부터)
  /** 날짜로 보기: 고른 기간(이름표용)과 [시작일, 끝 다음날) */
  period: string | null;
  range: [string, string] | null;
  byId: Record<string, Post>;
  done: boolean;
  loading: boolean;
  error: string | null;
  activity: ActivityEvent[];
  reset: (albumId: string) => void;
  loadFirst: () => Promise<void>;
  loadMore: () => Promise<void>;
  /** 맨 위 몇 개를 새로 받아 합쳐요 (새로 올린 사진 · 바뀐 리액션 · 지워진 게시물) */
  refresh: () => Promise<void>;
  put: (p: Post) => void;
  prepend: (p: Post) => void;
  remove: (id: string) => void;
  loadActivity: () => Promise<void>;
  setPeriod: (period: string | null, range: [string, string] | null) => void;
}

type HeadRequest = { added: Set<string>; removed: Set<string> };

// The API sorts by (created_at, id), both descending. Use the same key for
// page joins and locally uploaded posts (including equal timestamps).
const olderThan = (a: Post, b: Post) => a.createdAt < b.createdAt || (a.createdAt === b.createdAt && a.id < b.id);
const inRange = (p: Post, range: PostsState['range']) => {
  if (!range) return true;
  const at = (d: string) => new Date(+d.slice(0, 4), +d.slice(5, 7) - 1, +d.slice(8, 10)).toISOString();
  return Date.parse(p.createdAt) >= Date.parse(at(range[0])) && Date.parse(p.createdAt) < Date.parse(at(range[1]));
};

export const usePosts = create<PostsState>((set, get) => {
  // Displayed posts can include uploads that have not appeared in a server
  // response yet. Never use those posts to prove continuity or as a cursor.
  let serverIds = new Set<string>();
  let cursor: Post | undefined;
  let pageVersion = 0;
  let loadVersion = 0;
  let head: HeadRequest | null = null;
  let moreRemoved: Set<string> | null = null;

  const beginHead = () => (head = { added: new Set<string>(), removed: new Set<string>() });
  const clearScope = () => {
    head = null;
    moreRemoved = null;
    serverIds = new Set();
    cursor = undefined;
    pageVersion++;
    loadVersion++;
  };
  const applyHead = (page: Post[], request: HeadRequest, retainTail: boolean) => {
    const state = get();
    const byId = { ...state.byId };
    const last = page[page.length - 1];
    const fresh = page.filter((p) => !request.removed.has(p.id));
    fresh.forEach((p) => { byId[p.id] = p; });
    const ids = fresh.map((p) => p.id);
    // Only join an older cached tail if the last fresh server row is already
    // in the contiguous server cache. Otherwise reset to the fresh page so
    // loadMore can fetch every missing row across the gap.
    const tail = retainTail && page.length === PAGE && serverIds.has(last.id)
      ? state.list.filter((x) => serverIds.has(x) && !request.removed.has(x) && byId[x] && olderThan(byId[x], last))
      : [];
    if (!tail.length) {
      cursor = last;
      pageVersion++;
    }
    serverIds = new Set([...ids, ...tail]);
    const additions = state.list.filter((x) => request.added.has(x) && !request.removed.has(x)
      && byId[x] && byId[x].albumId === state.albumId && inRange(byId[x], state.range));
    const list = [...new Set([...ids, ...tail, ...additions])].sort((a, b) => olderThan(byId[a], byId[b]) ? 1 : olderThan(byId[b], byId[a]) ? -1 : 0);
    set({ list, byId, error: null, done: page.length < PAGE || (tail.length > 0 && state.done) });
  };

  return {
    albumId: null, list: [], byId: {}, done: false, loading: false, error: null, activity: [], period: null, range: null,

    reset(albumId) {
      if (get().albumId === albumId) return;
      clearScope();
      set({ albumId, list: [], byId: {}, done: false, loading: false, error: null, activity: [], period: null, range: null });
    },

    async loadFirst() {
      const { albumId: id, range } = get();
      if (!id) return;
      const request = beginHead();
      const version = ++loadVersion;
      moreRemoved = null;
      set({ loading: true, error: null });
      try {
        const page = await api.posts(id, { range }, PAGE);
        if (head !== request || get().albumId !== id || get().range !== range) return;
        applyHead(page, request, false);
      } catch (e) {
        if (head === request) set({ error: (e as Error).message });
      } finally {
        if (head === request) head = null;
        if (version === loadVersion) set({ loading: false });
      }
    },

    async loadMore() {
      const { albumId: id, range, loading, done } = get();
      if (!id || loading || done) return;
      const version = ++loadVersion;
      const pagination = pageVersion;
      const removed = new Set<string>();
      moreRemoved = removed;
      set({ loading: true });
      try {
        const page = await api.posts(id, { after: cursor, range }, PAGE);
        if (version !== loadVersion || pagination !== pageVersion || get().albumId !== id || get().range !== range) return;
        const next = { ...get().byId };
        const fresh = page.filter((p) => !removed.has(p.id));
        fresh.forEach((p) => { next[p.id] = p; serverIds.add(p.id); });
        if (page.length) cursor = page[page.length - 1];
        const list = [...new Set([...get().list, ...fresh.map((p) => p.id)])].sort((a, b) => olderThan(next[a], next[b]) ? 1 : olderThan(next[b], next[a]) ? -1 : 0);
        set({ list, byId: next, done: page.length < PAGE, error: null });
      } catch (e) {
        if (version === loadVersion && pagination === pageVersion) set({ error: (e as Error).message });
      } finally {
        if (moreRemoved === removed) moreRemoved = null;
        if (version === loadVersion) {
          set({ loading: false });
          // A refresh reset the cursor while this request was in flight. Finish
          // the requested scroll using the new cursor, not the stale page.
          if (pagination !== pageVersion && !get().done) await get().loadMore();
        }
      }
    },

    async refresh() {
      const { albumId: id, range } = get();
      if (!id) return;
      if (get().loading && !get().list.length) return;
      const request = beginHead();
      try {
        const page = await api.posts(id, { range }, PAGE);
        // The latest refresh wins, even for two requests in the same album/range.
        if (head !== request || get().albumId !== id || get().range !== range) return;
        applyHead(page, request, true);
      } catch {
        // 새로 고치기는 조용히 (다음에 다시 해요)
      } finally {
        if (head === request) head = null;
      }
    },

    setPeriod(period, range) {
      if (period === get().period) return;
      clearScope();
      set({ period, range, list: [], done: false, loading: false, error: null });
      get().loadFirst();
    },

    put(p) { set({ byId: { ...get().byId, [p.id]: p } }); },
    prepend(p) {
      const { albumId, range, list, byId } = get();
      if (p.albumId !== albumId || !inRange(p, range)) return;
      head?.added.add(p.id);
      head?.removed.delete(p.id);
      const next = { ...byId, [p.id]: p };
      const ordered = [p.id, ...list.filter((x) => x !== p.id)].sort((a, b) => olderThan(next[a], next[b]) ? 1 : olderThan(next[b], next[a]) ? -1 : 0);
      set({ byId: next, list: ordered });
    },
    remove(id) {
      head?.removed.add(id);
      head?.added.delete(id);
      moreRemoved?.add(id);
      serverIds.delete(id);
      const byId = { ...get().byId };
      delete byId[id];
      set({ byId, list: get().list.filter((x) => x !== id) });
    },

    async loadActivity() {
      const id = get().albumId;
      if (!id) return;
      const activity = await api.activity(id);
      if (get().albumId === id) set({ activity });
    },
  };
});
