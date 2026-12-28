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

export const usePosts = create<PostsState>((set, get) => ({
  albumId: null, list: [], byId: {}, done: false, loading: false, error: null, activity: [], period: null, range: null,

  reset(albumId) {
    if (get().albumId === albumId) return;
    set({ albumId, list: [], byId: {}, done: false, loading: false, error: null, activity: [], period: null, range: null });
  },

  async loadFirst() {
    const id = get().albumId;
    if (!id) return;
    set({ loading: true, error: null });
    try {
      const { range } = get();
      const page = await api.posts(id, { range }, PAGE);
      if (get().albumId !== id || get().range !== range) return;
      const byId = { ...get().byId };
      page.forEach((p) => { byId[p.id] = p; });
      const ids = page.map((p) => p.id);
      // 받는 사이 방금 올린 사진이 먼저 들어왔으면 지우지 말고 맨 위에 둬요
      const newer = get().list.filter((x) => !ids.includes(x) && byId[x] && (!page[0] || byId[x].createdAt > page[0].createdAt));
      set({ list: [...newer, ...ids], byId, done: page.length < PAGE });
    } catch (e) {
      set({ error: (e as Error).message });
    } finally {
      set({ loading: false });
    }
  },

  async loadMore() {
    const { albumId: id, loading, done, list, byId } = get();
    if (!id || loading || done) return;
    set({ loading: true });
    try {
      const { range } = get();
      const page = await api.posts(id, { after: byId[list[list.length - 1]], range }, PAGE);
      if (get().albumId !== id || get().range !== range) return;
      const next = { ...get().byId };
      page.forEach((p) => { next[p.id] = p; });
      set({ list: [...get().list, ...page.map((p) => p.id).filter((x) => !get().list.includes(x))], byId: next, done: page.length < PAGE });
    } catch (e) {
      set({ error: (e as Error).message });
    } finally {
      set({ loading: false });
    }
  },

  async refresh() {
    const { albumId: id, range } = get();
    if (!id) return;
    // 처음 불러오는 중이면 그걸로 충분해요
    if (get().loading && !get().list.length) return;
    try {
      const page = await api.posts(id, { range }, PAGE);
      if (get().albumId !== id || get().range !== range) return;
      const byId = { ...get().byId };
      page.forEach((p) => { byId[p.id] = p; });
      const ids = page.map((p) => p.id);
      const last = page[page.length - 1];
      // 받은 범위 안에 있던 예전 것은 새로 받은 걸로 바꾸고 (지워진 건 빠져요), 그보다 오래된 건 그대로 둬요
      const older = page.length < PAGE ? [] : get().list.filter((x) => !ids.includes(x) && byId[x]
        && (byId[x].createdAt < last.createdAt || (byId[x].createdAt === last.createdAt && x < last.id)));
      set({ list: [...ids, ...older], byId, error: null, done: page.length < PAGE ? true : older.length ? get().done : false });
    } catch {
      // 새로 고치기는 조용히 (다음에 다시 해요)
    }
  },

  setPeriod(period, range) {
    if (period === get().period) return;
    set({ period, range, list: [], done: false, loading: false, error: null });
    get().loadFirst();
  },

  put(p) { set({ byId: { ...get().byId, [p.id]: p } }); },
  prepend(p) { set({ byId: { ...get().byId, [p.id]: p }, list: [p.id, ...get().list.filter((x) => x !== p.id)] }); },
  remove(id) {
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
}));
