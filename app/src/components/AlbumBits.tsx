// 가족 탭과 앨범 설정이 함께 쓰는 것: 가족 목록 시트, 앨범 사진 바꾸기
import { useEffect, useRef, useState } from 'react';
import { useNavigate } from 'react-router-dom';
import { Sheet, afterBack, confirm, menu, progress, toast, askText } from './ui';
import { PeopleList, PersonRow } from './People';
import { Photo } from './Photo';
import { usePhotoURL } from '../hooks/usePhoto';
import { Icon } from './Icon';
import { useAlbum, useSession } from '../state/session';
import type { Album, Member } from '../lib/types';
import * as api from '../lib/api';
import { useMyDrive } from '../lib/drive';
import { loadCircles, useAlbumCircles } from '../lib/circles';
import { askDriveLink } from '../state/actions';
import { squarePhoto } from '../lib/image';
import { obj } from '../lib/korean';
import { spaceAmp } from '../lib/kids';
import s from './AlbumBits.module.css';

// ---------- 가족 N명 ----------
// 이름 · '나' · '관리자' · '부관리자'만 보여요
// 관리자는 ⋯ 로 부관리자 정하기/빼기 · 관리자 넘기기 · 내보내기, 부관리자는 일반 멤버 내보내기만
export function MembersSheet({ open, onClose }: { open: boolean; onClose: () => void }) {
  const album = useAlbum();
  const me = useSession((st) => st.me);
  const members = useSession((st) => st.members);
  useEffect(() => { if (open) useSession.getState().loadMembers().catch(() => {}); }, [open]);
  const isOwner = album?.myRole === 'owner';
  // 따로 보기 그룹 (관리자에게만) · 메모 (관리자 · 부관리자): 이름 옆에 보이고, ⋯ 에서 정해요
  const circles = useAlbumCircles(album?.id, isOwner && open);
  // 부관리자도 메모는 봐요 (붙이고 고치는 건 관리자만)
  const isDeputy = album?.myRole === 'admin';
  const [deputyNotes, setDeputyNotes] = useState<Record<string, string>>({});
  useEffect(() => {
    if (!open || !album || !isDeputy) return;
    let live = true;
    api.memberNotes(album.id).then((n) => live && setDeputyNotes(n));
    return () => { live = false; };
  }, [open, album?.id, isDeputy]); // eslint-disable-line react-hooks/exhaustive-deps
  const notes = isOwner ? circles.notes : isDeputy ? deputyNotes : {};
  if (!album || !me) return null;
  const circleName = (uid: string) => circles.list.find((c) => c.id === circles.memberOf[uid])?.name;
  const canManageRow = (m: Member) => m.userId !== me.id && (isOwner || (album.myRole === 'admin' && m.role === 'member'));

  const manage = async (uid: string) => {
    const m = members.find((x) => x.userId === uid)!;
    const v = await menu<string>([
      ...(isOwner ? [
        m.role === 'admin' ? { label: '부관리자에서 빼기', value: 'member', icon: 'shield' as const } : { label: '부관리자로 정하기', value: 'admin', icon: 'shield' as const },
        { label: circles.notes[uid] ? `메모 고치기 (‘${circles.notes[uid]}’)` : '메모 붙이기 (관리자 · 부관리자만 보여요)', value: 'note', icon: 'edit' as const },
        { label: '관리자 넘기기', value: 'transfer', icon: 'crown' as const },
        ...(circles.list.length ? [{ label: circleName(uid) ? `따로 보기: ‘${circleName(uid)}’ (바꾸기)` : '따로 보기 그룹에 넣기', value: 'circle', icon: 'users' as const }] : []),
      ] : []),
      { label: '앨범에서 내보내기', value: 'remove', icon: 'logout' as const, danger: true },
    ], circles.notes[uid] ? `${m.displayName} · ${circles.notes[uid]}` : m.displayName);
    try {
      if (v === 'note') await editNote(album.id, m, circles.notes[uid] || '');
      if (v === 'admin' || v === 'member') { await api.setRole(album.id, uid, v); toast(v === 'admin' ? `${obj(m.displayName)} 부관리자로 정했어요` : '부관리자에서 뺐어요'); }
      if (v === 'circle') {
        const cur = circles.memberOf[uid];
        const to = await menu<string>([
          ...circles.list.filter((c) => c.id !== cur).map((c) => ({ label: `‘${c.name}’에 넣기`, value: c.id, icon: 'users' as const })),
          ...(cur ? [{ label: '그룹에서 빼기 (모두에게 보여요)', value: '', icon: 'logout' as const }] : []),
        ], m.displayName);
        if (to === null) return;
        await api.setMemberCircle(album.id, uid, to || null);
        await loadCircles(album.id);
        toast(to ? `${obj(m.displayName)} ‘${circles.list.find((c) => c.id === to)?.name}’에 넣었어요` : '그룹에서 뺐어요');
      }
      if (v === 'transfer') {
        if (!(await confirm({ title: `${m.displayName}에게 관리자를 넘길까요?`, message: '관리자는 한 명이에요. 넘기면 나는 부관리자가 되고, 부관리자를 정하거나 앨범을 지우는 건 새 관리자만 할 수 있어요.', ok: '넘기기' }))) return;
        await api.transferOwner(album.id, uid);
        await useSession.getState().loadAlbums();
        toast(`${m.displayName}에게 관리자를 넘겼어요`);
      }
      if (v === 'remove') {
        if (!(await confirm({ title: `${obj(m.displayName)} 내보낼까요?`, message: '예전 초대 코드로 다시 못 들어오게 초대 코드가 새로 바뀌어요.', ok: '내보내기', danger: true }))) return;
        const code = await api.removeMember(album.id, uid);
        useSession.getState().patchAlbum({ inviteCode: code });
        toast('내보냈어요. 초대 코드가 바뀌었어요.');
      }
      if (v) await useSession.getState().loadMembers();
    } catch (e) { toast((e as Error).message); }
  };

  // 나 → 관리자 → 부관리자 → 가나다
  const ordered = [...members].sort((a, b) => {
    const rank = (m: typeof a) => (m.userId === me.id ? 0 : m.role === 'owner' ? 1 : m.role === 'admin' ? 2 : 3);
    return rank(a) - rank(b) || a.displayName.localeCompare(b.displayName, 'ko');
  });
  return (
    <Sheet open={open} onClose={onClose} title={`멤버 ${members.length}명`}>
      <PeopleList>
        {ordered.map((m) => (
          <PersonRow key={m.userId} m={m} me={m.userId === me.id} tag={circleName(m.userId)} note={notes[m.userId]} action={canManageRow(m)
            ? <button className={s.more} onClick={() => manage(m.userId)} aria-label={`${m.displayName} 관리`} data-member={m.userId}><Icon name="more" size={20} /></button>
            : undefined} />
        ))}
      </PeopleList>
    </Sheet>
  );
}

/** 관리자 메모 쓰기 (관리자에게만 보여요 · 비우면 지워요) */
export async function editNote(albumId: string, m: Member, cur: string) {
  const t = await askText({ title: `${m.displayName} 메모`, message: '관리자 · 부관리자에게만 보여요. 이름이 같은 사람을 구별할 때 써요.\n비우고 저장하면 지워져요.', value: cur, placeholder: '예) 새아버지', maxLength: 20 });
  if (t === null || t.trim() === cur) return;
  await api.setMemberNote(albumId, m.userId, t);
  await loadCircles(albumId);
  toast(t.trim() ? '메모를 붙였어요 (관리자 · 부관리자에게만 보여요)' : '메모를 지웠어요');
}

// ---------- '씩씩이 & 튼튼이' (가운데 &는 가볍게) ----------
// 줄이 넘치면 '씩씩이' / '& 튼튼이'로 나뉘어요 (& 뒤는 붙는 빈칸)
export function AmpText({ text, className = '' }: { text: string; className?: string }) {
  const parts = spaceAmp(text).split(' & ');
  return (
    <span className={className}>
      {parts.map((p, i) => <span key={i}>{i > 0 && <>{' '}<i className={s.amp}>&amp;</i>{'\u00a0'}</>}{p}</span>)}
    </span>
  );
}

// ---------- 앨범 사진 ----------
export function CoverFace({ size = 88, album: given }: { size?: number; album?: Album }) {
  const current = useAlbum();
  const album = given || current!;
  // 지워진 사진이면 첫 글자로 (사진이 없다는 글씨가 동그라미 안에 뜨지 않게)
  const { failed } = usePhotoURL(album.id, album.cover || null);
  return (
    <span className={s.face} style={{ width: size, height: size }}>
      {album.cover && !failed
        ? <Photo albumId={album.id} path={album.cover} className={s.faceImg} eager />
        : <span className={s.initial} style={{ fontSize: size * 0.36 }}>{((album.kind === 'baby' ? album.babyName : '') || album.name).trim()[0]}</span>}
    </span>
  );
}

// 관리자가 앨범 사진을 바꿀 때: 메뉴 → 앨범 사진에서 고르기 / 휴대폰에서 고르기 / 지우기
export function useCoverChanger() {
  const album = useAlbum();
  const nav = useNavigate();
  const [picking, setPicking] = useState(false);
  const file = useRef<HTMLInputElement>(null);

  const save = async (path: string) => {
    if (!album) return;
    try {
      await api.setCover(album.id, path, album.cover);
      useSession.getState().patchAlbum({ cover: path });
      setPicking(false);
      toast(path ? '앨범 사진을 바꿨어요' : '앨범 사진을 지웠어요');
    } catch (e) { toast((e as Error).message); }
  };
  const upload = async (f: File) => {
    if (!album) return;
    const p = progress('사진을 올리는 중');
    try {
      const path = await api.uploadCover(album.id, await squarePhoto(f, 480), album.cover);
      useSession.getState().patchAlbum({ cover: path });
      p.close();
      toast('앨범 사진을 바꿨어요');
    } catch (e) { p.close(); toast((e as Error).message); }
  };
  const open = async () => {
    if (!album) return;
    const v = await menu([
      { label: '앨범 사진에서 고르기', value: 'album', icon: 'grid' as const },
      { label: '휴대폰에서 고르기', value: 'phone', icon: 'image' as const },
      ...(album.cover ? [{ label: '앨범 사진 지우기', value: 'none', icon: 'trash' as const, danger: true }] : []),
    ], '앨범 사진 바꾸기');
    if (v === 'album') setPicking(true);
    // 휴대폰 사진은 내 구글 드라이브에 올려요 (연동한 사람만) → 연동 전이면 설정으로
    if (v === 'phone' && !useMyDrive.getState().email) { if (await askDriveLink()) { await afterBack(); nav('/settings/upload'); } return; }
    if (v === 'phone') file.current?.click();
    if (v === 'none') save('');
  };
  const ui = (
    <>
      <input ref={file} type="file" accept="image/*" className="sr-only" data-f="cover-file"
        onChange={(e) => { const f = e.target.files?.[0]; e.target.value = ''; if (f) upload(f); }} />
      <CoverPicker open={picking} onClose={() => setPicking(false)} onPick={save} />
    </>
  );
  return { open, ui };
}

// 앨범 사진에서 고르기: 모든 사진을 3열로
function CoverPicker({ open, onClose, onPick }: { open: boolean; onClose: () => void; onPick: (path: string) => void }) {
  const album = useAlbum();
  const [items, setItems] = useState<api.GridItem[] | null>(null);
  useEffect(() => {
    if (!open || !album) return;
    let live = true;
    // '관리자만' 게시물의 사진은 고를 수 없어요 (앨범 사진은 모든 멤버에게 보여서)
    // 따로 보기 그룹 사람이 올린 사진도 빼요 (다른 그룹 사람에게 보이면 안 돼서). 나간 사람 사진은 모두에게 보여요
    // 멤버 목록은 새로 받아요 (받아 둔 목록이 비어 있으면 그룹 사람을 '나간 사람'으로 잘못 알아요)
    Promise.all([api.allPhotos(album.id, { everyone: true }), api.commonMembers(album.id), api.members(album.id)]).then(([l, common, list]) => {
      const members = new Set(list.map((m) => m.userId));
      if (live) setItems(common ? l.filter((it) => common.has(it.authorId) || !members.has(it.authorId)) : l);
    }, (e) => { toast((e as Error).message); onClose(); });
    return () => { live = false; };
  }, [open, album?.id]); // eslint-disable-line react-hooks/exhaustive-deps
  if (!album) return null;
  return (
    <Sheet open={open} onClose={onClose} title="앨범 사진 고르기" tall>
      {!items ? <div className={s.loading} /> : items.length ? (
        <div className={s.pick}>
          {items.map((it) => (
            <button key={it.thumb} className={`${s.pickTile} ${album.cover === it.thumb ? s.current : ''}`} onClick={() => onPick(it.thumb)} aria-label="이 사진으로" data-cover-pick>
              <Photo albumId={album.id} path={it.thumb} ph={it.ph} className={s.pickImg} />
            </button>
          ))}
        </div>
      ) : <p className={s.empty}>아직 사진이 없어요</p>}
    </Sheet>
  );
}
