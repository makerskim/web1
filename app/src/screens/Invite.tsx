import { useEffect, useState } from 'react';
import { Sheet, toast, copyText } from '../components/ui';
import { Button } from '../components/Button';
import { Icon } from '../components/Icon';
import { QR, qrImage } from '../components/QR';
import { useAlbum } from '../state/session';
import { useAlbumCircles } from '../lib/circles';
import * as api from '../lib/api';
import { callName } from '../lib/korean';
import type { Album } from '../lib/types';
import s from './Invite.module.css';

export const inviteLink = (code: string) => `${location.origin}${location.pathname}?invite=${code}`;
export const fmtCode = (c: string) => `${c.slice(0, 4)}-${c.slice(4)}`;
const fmt = fmtCode;
/** 초대 글 (대화방에 붙여 넣는 것) */
export function inviteText(album: Album, code: string) {
  const baby = album.babyName ? callName(album.babyName) : '우리 아이';
  return `${album.kind === 'baby' ? `${baby} 사진` : `‘${album.name}’`} 앨범에 초대해요 🤍\n카카오나 구글로 로그인한 뒤 초대 코드 ${fmt(code)} 를 넣어 주세요.\n${inviteLink(code)}`;
}
/** 초대 글 보내기 (공유 창이 없으면 복사) */
export async function shareInvite(album: Album, code: string) {
  const text = inviteText(album, code);
  if (navigator.share) {
    try { await navigator.share({ text }); return; } catch (e) { if ((e as Error).name === 'AbortError') return; }
  }
  if (await copyText(text)) toast(`초대 글을 복사했어요. ${album.kind === 'group' ? '단체' : '가족'} 대화방에 붙여 넣어 주세요.`);
}

export function InviteSheet({ open, onClose, welcome = false }: { open: boolean; onClose: () => void; welcome?: boolean }) {
  const album = useAlbum();
  const isOwner = album?.myRole === 'owner';
  // 따로 보기: 관리자는 어느 그룹으로 초대할지 골라요 ('' = 공통 가족). 그룹에 있는 멤버는 자기 그룹 코드로 초대해요
  const circles = useAlbumCircles(album?.id, !!isOwner && open);
  const [target, setTarget] = useState('');
  const [mine, setMine] = useState<string | null>(null);
  useEffect(() => {
    if (!open || !album || isOwner) return;
    let live = true;
    api.myInviteCode(album.id, album.inviteCode).then((c) => live && setMine(c));
    return () => { live = false; };
  }, [open, album?.id, isOwner]); // eslint-disable-line react-hooks/exhaustive-deps
  if (!album) return null;
  const group = album.kind === 'group';
  const chosen = circles.list.find((c) => c.id === target);
  const code = isOwner ? chosen?.inviteCode || album.inviteCode : mine || album.inviteCode;
  const link = inviteLink(code);
  const share = () => shareInvite(album, code);
  // QR 사진: 대화방에 보내거나 저장해 두고 보여 주기
  const shareQR = async () => {
    try {
      const blob = await qrImage(link, album.name, fmt(code));
      const file = new File([blob], `${album.name.replace(/[\\/:*?"<>|]/g, '')}_초대QR.png`, { type: 'image/png' });
      if (navigator.canShare?.({ files: [file] })) {
        try { await navigator.share({ files: [file], text: `${album.name} 초대 QR이에요. 카메라로 찍으면 들어올 수 있어요.` }); return; } catch (e) { if ((e as Error).name === 'AbortError') return; }
      }
      const a = document.createElement('a');
      a.href = URL.createObjectURL(file);
      a.download = file.name;
      a.click();
      setTimeout(() => URL.revokeObjectURL(a.href), 2000);
      toast('QR 사진을 저장했어요');
    } catch (e) { toast((e as Error).message); }
  };
  const copyLink = async () => { if (await copyText(link)) toast('초대 링크를 복사했어요'); };
  return (
    <Sheet open={open} onClose={onClose} title={welcome ? '앨범을 만들었어요' : '초대하기'}>
      <div className={s.wrap}>
        <p className={s.lead}>{welcome ? `이제 ${group ? '멤버를' : '가족을'} 초대해 보세요. ` : ''}카메라로 QR을 찍거나, 로그인한 뒤 초대 코드를 넣으면 들어올 수 있어요.</p>
        {/* 따로 보기 그룹이 있으면 (관리자): 어느 그룹으로 초대할지 */}
        {isOwner && circles.list.length > 0 && (
          <div className={s.targets} role="radiogroup" aria-label="초대할 그룹" data-f="invite-target">
            {[{ id: '', name: '공통 가족' }, ...circles.list].map((c) => (
              <button key={c.id} type="button" role="radio" aria-checked={target === c.id} className={target === c.id ? s.targetOn : ''} onClick={() => setTarget(c.id)} data-target={c.id}>{c.name}</button>
            ))}
          </div>
        )}
        {isOwner && chosen && <p className={s.targetNote}>이 코드로 들어오면 처음부터 ‘{chosen.name}’이에요. 다른 그룹 사람과는 서로 안 보여요.</p>}
        <div className={s.card}>
          <div className={s.qrBox}><QR text={link} size={148} /></div>
          <button className={s.code} onClick={async () => { if (await copyText(code)) toast('코드를 복사했어요'); }} aria-label="초대 코드 복사">
            <small>초대 코드</small>
            <strong data-code={code}>{fmt(code)}</strong>
            <span>눌러서 복사</span>
          </button>
        </div>
        <Button size="lg" block onClick={share} data-f="invite-share"><Icon name="share" size={20} /> 초대 링크 보내기</Button>
        <div className={s.two}>
          <Button variant="secondary" onClick={shareQR} data-f="invite-qr"><Icon name="qr" size={18} /> QR 사진 보내기</Button>
          <Button variant="secondary" onClick={copyLink} data-f="invite-copy"><Icon name="link" size={18} /> 링크 복사</Button>
        </div>
        {welcome && <Button size="lg" block variant="plain" onClick={onClose}>나중에 할게요</Button>}
      </div>
    </Sheet>
  );
}
