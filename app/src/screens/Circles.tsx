// 따로 보기 (관리자만): 사이가 복잡한 가족을 그룹으로 나눠요
// - 서로 다른 그룹 사람끼리는 멤버 목록 · 올린 사진 · 댓글 · 리액션 · 소식 · 알림이 서로 안 보여요
// - 그룹에 넣지 않은 사람(공통 가족)과 관리자는 모두 보고, 모두에게 보여요
// - 그룹마다 초대 링크가 따로 있어서, 그 링크로 들어오면 처음부터 그 그룹이에요
import { useEffect, useState } from 'react';
import { Page, TopBar } from '../components/Bars';
import { Field, Group, Row } from '../components/Form';
import { Sheet, confirm, menu, toast } from '../components/ui';
import { Button } from '../components/Button';
import { Icon } from '../components/Icon';
import { Avatar } from '../components/Avatar';
import { editNote } from '../components/AlbumBits';
import { useAlbum, useSession } from '../state/session';
import { loadCircles, useAlbumCircles } from '../lib/circles';
import { fmtCode, shareInvite } from './Invite';
import { ieyo, obj } from '../lib/korean';
import { fmtShort } from '../lib/dates';
import * as api from '../lib/api';
import type { Member } from '../lib/types';
import s from './Settings.module.css';

export function Circles() {
  const album = useAlbum()!;
  const me = useSession((st) => st.me)!;
  const members = useSession((st) => st.members);
  const isOwner = album.myRole === 'owner';
  const { list, memberOf, notes, loaded } = useAlbumCircles(album.id, isOwner);
  // 그룹 이름 정하기: 새로 만들기(id null) · 이름 바꾸기
  const [naming, setNaming] = useState<{ id: string | null; name: string } | null>(null);
  useEffect(() => { useSession.getState().loadMembers().catch(() => {}); }, [album.id]);

  if (!isOwner) {
    return (
      <Page>
        <TopBar back title="따로 보기" />
        <div className={s.page}><p className={s.ownerOnly}>따로 보기는 앨범 관리자만 정할 수 있어요.</p></div>
      </Page>
    );
  }

  const run = async (job: () => Promise<unknown>, done: string) => {
    try { await job(); await loadCircles(album.id); await useSession.getState().loadMembers(); toast(done); } catch (e) { toast((e as Error).message); }
  };
  const others = members.filter((m) => m.userId !== me.id && m.role !== 'owner');
  const common = others.filter((m) => !memberOf[m.userId]);
  const mine = members.find((m) => m.userId === me.id);
  const nameOf = (id: string) => list.find((c) => c.id === id)?.name || '';
  // 이름이 같은 사람(예: 할아버지 두 분)은 들어온 날로 구별해요
  // (같은 날 들어왔으면 시각까지)
  const joined = (m: Member) => {
    const twins = members.filter((x) => x.userId !== m.userId && x.displayName.trim() === m.displayName.trim());
    if (!twins.length) return '';
    const day = fmtShort(m.joinedAt);
    const t = new Date(m.joinedAt);
    const time = twins.some((x) => fmtShort(x.joinedAt) === day) ? ` ${t.getHours()}:${String(t.getMinutes()).padStart(2, '0')}` : '';
    return `${day}${time} 들어옴`;
  };
  // 관리자 메모가 있으면 메모로, 없으면 (이름이 같을 때) 들어온 날로
  const hint = (m: Member) => notes[m.userId] || joined(m);
  const who = (m: Member) => (hint(m) ? `${m.displayName} · ${hint(m)}` : m.displayName);

  // 새 그룹: 이름을 묻지 않고 '그룹1', '그룹2' … 비어 있는 번호로 바로 만들어요 (이름은 그룹 관리에서 바꿀 수 있어요)
  const newCircle = async () => {
    const used = new Set(list.map((c) => c.name.trim()));
    let i = 1; while (used.has(`그룹${i}`)) i++;
    const n = `그룹${i}`;
    await run(() => api.createCircle(album.id, n), `‘${n}’${ieyo(n) === '예요' ? '를' : '을'} 만들었어요. 멤버를 넣거나 초대 링크를 보내 보세요`);
  };
  const saveName = async () => {
    if (!naming) return;
    const n = naming.name.trim();
    if (!n) return toast('그룹 이름을 적어 주세요');
    const id = naming.id;
    setNaming(null);
    await run(() => (id ? api.renameCircle(id, n) : api.createCircle(album.id, n)), id ? '이름을 바꿨어요' : `‘${n}’ 그룹을 만들었어요. 멤버를 넣거나 초대 링크를 보내 보세요`);
  };
  // 한 사람을 어느 그룹에 둘지
  const movePerson = async (m: Member) => {
    const cur = memberOf[m.userId];
    const v = await menu<string>([
      ...list.filter((c) => c.id !== cur).map((c) => ({ label: `‘${c.name}’에 넣기`, value: c.id, icon: 'users' as const })),
      ...(cur ? [{ label: '그룹에서 빼기 (모두에게 보여요)', value: '', icon: 'logout' as const }] : []),
      { label: notes[m.userId] ? '메모 고치기' : '메모 붙이기 (관리자 · 부관리자만 보여요)', value: 'note', icon: 'edit' as const },
    ], who(m));
    if (v === null) return;
    if (v === 'note') {
      try { await editNote(album.id, m, notes[m.userId] || ''); } catch (e) { toast((e as Error).message); }
      return;
    }
    if (v === '' && !(await confirm({ title: `${obj(m.displayName)} 그룹에서 뺄까요?`, message: '공통이 되어 모든 멤버에게 보이고, 모든 멤버를 보게 돼요.', ok: '빼기' }))) return;
    await run(() => api.setMemberCircle(album.id, m.userId, v || null), v ? `${obj(m.displayName)} ‘${nameOf(v)}’에 넣었어요` : '그룹에서 뺐어요');
  };
  // 그룹에 사람 넣기 (아직 그 그룹이 아닌 사람 중에서)
  const addTo = async (circleId: string) => {
    const pick = others.filter((m) => memberOf[m.userId] !== circleId);
    if (!pick.length) return toast('넣을 수 있는 멤버가 없어요. 초대 링크로 새로 초대해 보세요');
    const v = await menu<string>(pick.map((m) => ({ label: memberOf[m.userId] ? `${who(m)} · 지금 ‘${nameOf(memberOf[m.userId])}’` : who(m), value: m.userId, icon: 'user' as const })), `‘${nameOf(circleId)}’에 넣을 사람`);
    const m = pick.find((x) => x.userId === v);
    if (m) await run(() => api.setMemberCircle(album.id, m.userId, circleId), `${obj(m.displayName)} ‘${nameOf(circleId)}’에 넣었어요`);
  };
  const circleMenu = async (id: string) => {
    const c = list.find((x) => x.id === id)!;
    const v = await menu([
      { label: '초대 링크 보내기', value: 'share', icon: 'send' as const },
      { label: '이름 바꾸기', value: 'rename', icon: 'edit' as const },
      { label: '초대 코드 새로 만들기', value: 'code', icon: 'refresh' as const },
      { label: '그룹 지우기', value: 'delete', icon: 'trash' as const, danger: true },
    ], c.name);
    if (v === 'share') shareInvite(album, c.inviteCode);
    if (v === 'rename') setNaming({ id, name: c.name });
    if (v === 'code' && await confirm({ title: '초대 코드를 새로 만들까요?', message: '지금 코드로는 더 이상 이 그룹에 들어올 수 없어요. 이미 들어온 멤버는 그대로예요.', ok: '새로 만들기' })) {
      await run(() => api.resetCircleInvite(id), '초대 코드를 새로 만들었어요');
    }
    if (v === 'delete' && await confirm({ title: `‘${c.name}’ 그룹을 지울까요?`, message: '이 그룹 사람은 공통이 되어, 다른 그룹 사람과 서로 보이게 돼요.\n그룹 기념일도 함께 지워져요.', ok: '지우기', danger: true })) {
      await run(() => api.deleteCircle(id), '그룹을 지웠어요');
    }
  };
  const person = (m: Member) => (
    <Row key={m.userId} icon={<Avatar src={m.avatar} name={m.displayName} size={32} />} label={m.displayName} detail={hint(m) || undefined} onClick={() => movePerson(m)} data-circle-person={m.userId} />
  );

  return (
    <Page>
      <TopBar back title="따로 보기" />
      <div className={s.page}>
        <p className={s.kindNote}>
          <b>같은 그룹끼리만</b> 서로 보여요. <b>공통</b>은 모두를 보고, 모두에게 보여요.
        </p>
        {/* 공통이 맨 위, 그다음 그룹1 · 그룹2 … */}
        <Group title="공통 (모두 보임)" footer="관리자는 늘 공통이에요.">
          <Row icon={<Avatar src={mine?.avatar || ''} name={mine?.displayName || album.myName} size={32} />} label={mine?.displayName || album.myName} detail="나 · 관리자" chevron={false} data-circle-me="" />
          {common.map(person)}
        </Group>
        {loaded && list.map((c) => {
          const inIt = others.filter((m) => memberOf[m.userId] === c.id);
          return (
            <Group key={c.id} title={c.name} footer={<>초대 코드 {fmtCode(c.inviteCode)} · 이 링크로 들어오면 처음부터 <span style={{ whiteSpace: 'nowrap' }}>‘{c.name}’{ieyo(c.name)}</span></>}>
              {inIt.map(person)}
              <Row icon={<Icon name="plus" size={18} />} label="멤버 넣기" onClick={() => addTo(c.id)} chevron={false} data-circle-add={c.id} />
              <Row icon={<Icon name="send" size={18} />} label="초대 링크 보내기" onClick={() => shareInvite(album, c.inviteCode)} chevron={false} data-circle-share={c.id} />
              <Row icon={<Icon name="more" size={18} />} label="그룹 관리" detail="이름 · 코드 · 지우기" onClick={() => circleMenu(c.id)} data-circle-menu={c.id} />
            </Group>
          );
        })}
        <Group footer={list.length >= 10 ? '그룹은 10개까지 만들 수 있어요.' : undefined}>
          {list.length < 10 && <Row icon={<Icon name="plus" size={20} />} label="새 그룹 만들기" onClick={newCircle} data-circle-new="" />}
        </Group>
      </div>
      <Sheet open={!!naming} onClose={() => setNaming(null)} title={naming?.id ? '그룹 이름 바꾸기' : '새 그룹 만들기'}>
        {naming && (
          <form className={s.sheetFoot} onSubmit={(e) => { e.preventDefault(); saveName(); }} style={{ display: 'flex', flexDirection: 'column', gap: 'var(--s-4)' }}>
            <Group footer="그룹 이름은 관리자에게만 보여요.">
              <Field label="그룹 이름" value={naming.name} onChange={(e) => setNaming({ ...naming, name: e.target.value })} maxLength={20} placeholder="예) 그룹1" autoFocus name="circle-name" />
            </Group>
            <Button size="lg" block type="submit" data-save>{naming.id ? '바꾸기' : '만들기'}</Button>
          </form>
        )}
      </Sheet>
    </Page>
  );
}
