// 따로 보기 (관리자만): 그룹 목록과 누가 어느 그룹인지 — 관리자 화면들(멤버 · 초대 · 기념일 · 따로 보기)이 함께 써요
import { useEffect } from 'react';
import { create } from 'zustand';
import * as api from './api';
import type { Circle } from './types';

// notes: 관리자 메모 (멤버마다, 관리자에게만 보여요)
interface CirclesState { albumId: string | null; list: Circle[]; memberOf: Record<string, string>; notes: Record<string, string>; loaded: boolean }
export const useCircles = create<CirclesState>(() => ({ albumId: null, list: [], memberOf: {}, notes: {}, loaded: false }));

const EMPTY: CirclesState = { albumId: null, list: [], memberOf: {}, notes: {}, loaded: false };

/** 다시 받기 (데이터베이스가 아직 예전이면 그룹 없음) */
export async function loadCircles(albumId: string) {
  const notes = await api.memberNotes(albumId);
  try {
    const r = await api.circles(albumId);
    useCircles.setState({ albumId, list: r.list, memberOf: r.memberOf, notes, loaded: true });
  } catch {
    useCircles.setState({ ...EMPTY, albumId, notes, loaded: true });
  }
}

/** 관리자 화면에서: 이 앨범의 그룹 (관리자가 아니면 빈 목록 — 관리자만 읽을 수 있어요) */
export function useAlbumCircles(albumId: string | undefined, isOwner: boolean): CirclesState {
  useEffect(() => { if (albumId && isOwner) loadCircles(albumId); }, [albumId, isOwner]);
  const st = useCircles();
  return isOwner && st.albumId === albumId ? st : EMPTY;
}
