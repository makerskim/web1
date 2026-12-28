-- ============================================================
--  Pastel Memories · Supabase 데이터베이스 설정 (v2: 카카오·구글 로그인)
--  Supabase 대시보드 → SQL Editor → 이 파일 내용을 전부 붙여넣고 [Run]
--  (여러 번 실행해도 안전해요)
-- ============================================================

-- ---------- 표(테이블) ----------

create table if not exists public.families (
  id              uuid primary key default gen_random_uuid(),
  name            text not null check (char_length(name) between 1 and 40),
  baby_name       text not null default '' check (char_length(baby_name) <= 20),
  baby_birthday   date,
  invite_code     text not null unique,
  storage         text not null default 'supabase' check (storage in ('supabase', 'drive')),
  drive_folder_id text,
  drive_email     text,
  cover           text not null default '',
  created_by      uuid not null default auth.uid(),
  created_at      timestamptz not null default now()
);
-- v1에서 올린 경우를 위해 (여러 번 실행해도 안전)
alter table public.families add column if not exists storage text not null default 'supabase';
alter table public.families add column if not exists drive_folder_id text;
alter table public.families add column if not exists drive_email text;
alter table public.families drop constraint if exists families_storage_check;
alter table public.families add constraint families_storage_check check (storage in ('supabase', 'drive'));
-- 사진·동영상은 이제 언제나 올린 사람의 구글 드라이브에 저장해요 (Supabase 저장소에는 새로 올리지 않아요)
alter table public.families alter column storage set default 'drive';
update public.families set storage = 'drive' where storage <> 'drive';
-- 앨범 사진(가족 탭 맨 위): 비어 있음 / 이 앨범 게시물의 작은 사진 / 관리자가 올린 사진 '가족ID/cover/시각.jpg' / 드라이브 파일
alter table public.families add column if not exists cover text not null default '';
alter table public.families drop constraint if exists families_cover_check;
alter table public.families add constraint families_cover_check check (
  cover = ''
  or cover ~ ('^' || id::text || '/(cover/[0-9]+|[0-9a-f-]{36}/[0-9]+_t)\.jpg$')
  or cover ~ '^(drive|gd):[A-Za-z0-9_-]{10,200}$');
-- 아이들(태명·이름·생일)과 앨범 소개 — 한 명이 기본, 쌍둥이·다둥이는 여러 명
alter table public.families add column if not exists children jsonb not null default '[]';
alter table public.families add column if not exists bio text not null default '';
alter table public.families drop constraint if exists families_bio_check;
alter table public.families add constraint families_bio_check check (char_length(bio) <= 150);
-- 앨범 종류: 아기 앨범(baby) / 가족 앨범(family) / 친구·모임 앨범(group). 가족·모임은 시작일(since, 없으면 만든 날)부터 함께한 날을 세요
alter table public.families add column if not exists kind text not null default 'baby';
alter table public.families drop constraint if exists families_kind_check;
alter table public.families add constraint families_kind_check check (kind in ('baby', 'family', 'group'));
alter table public.families add column if not exists since date;
-- 기념일 (모든 앨범): [{id, name, date 'YYYY-MM-DD', yearly}] 10개까지
alter table public.families add column if not exists days jsonb not null default '[]';
create or replace function public.valid_days(d jsonb)
returns boolean language sql immutable as $$
  -- 기념일 30개까지: 이름 · 양력 날짜 · 생일인지 · 반복(매년 · 매월 · 매주 · N일마다 · 100일·주년 · 한 번) · 음력
  select jsonb_typeof(d) = 'array' and jsonb_array_length(d) <= 30 and pg_column_size(d) < 16000
    and not exists (
      select 1 from jsonb_array_elements(d) x
      where jsonb_typeof(x) <> 'object'
         or char_length(coalesce(x->>'id', '')) > 40
         or jsonb_typeof(x->'name') is distinct from 'string' or char_length(x->>'name') not between 1 and 20
         or jsonb_typeof(x->'date') is distinct from 'string' or (x->>'date') !~ '^\d{4}-\d{2}-\d{2}$'
         or (x ? 'yearly' and jsonb_typeof(x->'yearly') <> 'boolean')
         or (x ? 'birthday' and jsonb_typeof(x->'birthday') <> 'boolean')
         or (x ? 'repeat' and coalesce(x->>'repeat', '') not in ('yearly', 'monthly', 'weekly', 'days', 'count', 'once'))
         or (x ? 'every' and case when jsonb_typeof(x->'every') = 'number' then (x->>'every')::numeric not between 2 and 10000 else true end)
         or (x ? 'lunar' and case when jsonb_typeof(x->'lunar') = 'object'
               and jsonb_typeof(x->'lunar'->'y') = 'number' and jsonb_typeof(x->'lunar'->'m') = 'number' and jsonb_typeof(x->'lunar'->'d') = 'number'
               and coalesce(jsonb_typeof(x->'lunar'->'leap'), 'boolean') = 'boolean'
             then (x->'lunar'->>'y')::numeric not between 1000 and 2100 or (x->'lunar'->>'m')::numeric not between 1 and 12 or (x->'lunar'->>'d')::numeric not between 1 and 30
             else true end))
$$;
alter table public.families drop constraint if exists families_days_check;
alter table public.families add constraint families_days_check check (public.valid_days(days));
create or replace function public.valid_children(c jsonb)
returns boolean language sql immutable as $$
  select jsonb_typeof(c) = 'array' and jsonb_array_length(c) <= 6 and pg_column_size(c) < 4000
    and not exists (
      select 1 from jsonb_array_elements(c) x
      where jsonb_typeof(x) <> 'object'
         or char_length(coalesce(x->>'id', '')) > 40
         or char_length(coalesce(x->>'nickname', '')) > 20
         or char_length(coalesce(x->>'name', '')) > 20
         or (jsonb_typeof(x->'birthday') = 'string' and (x->>'birthday') !~ '^\d{4}-\d{2}-\d{2}$')
         or (x ? 'birthday' and jsonb_typeof(x->'birthday') not in ('string', 'null'))
         or (x ? 'born' and jsonb_typeof(x->'born') <> 'boolean')
         -- 임신 시작일 (없거나 'YYYY-MM-DD')
         or (jsonb_typeof(x->'start') = 'string' and (x->>'start') !~ '^\d{4}-\d{2}-\d{2}$')
         or (x ? 'start' and jsonb_typeof(x->'start') not in ('string', 'null')))
$$;
alter table public.families drop constraint if exists families_children_check;
alter table public.families add constraint families_children_check check (public.valid_children(children));
-- 예전 앨범은 baby_name·baby_birthday를 첫째 아이로 옮겨요
update public.families
set children = jsonb_build_array(jsonb_build_object('id', gen_random_uuid()::text, 'nickname', '', 'name', baby_name, 'birthday', baby_birthday,
                                                    'born', baby_birthday is not null and baby_birthday <= current_date))
where children = '[]'::jsonb and (baby_name <> '' or baby_birthday is not null);
-- 아이마다 '태어났는지'를 적어 둬요 (지난 날짜는 생일, 앞으로의 날짜는 출산 예정일)
-- 이렇게 해 두면 예정일이 지나도 '태어났어요'를 누르기 전까지는 태어났다고 하지 않아요
update public.families f
set children = (
  select jsonb_agg(case when x ? 'born' or jsonb_typeof(x->'birthday') <> 'string' then x
                        else x || jsonb_build_object('born', (x->>'birthday') <= to_char(current_date, 'YYYY-MM-DD')) end
                   order by i)
  from jsonb_array_elements(f.children) with ordinality as t(x, i))
where jsonb_typeof(f.children) = 'array' and jsonb_array_length(f.children) > 0
  and exists (select 1 from jsonb_array_elements(f.children) x where not x ? 'born' and jsonb_typeof(x->'birthday') = 'string');

create table if not exists public.members (
  family_id    uuid not null references public.families(id) on delete cascade,
  user_id      uuid not null default auth.uid() references auth.users(id) on delete cascade,
  display_name text not null check (char_length(display_name) between 1 and 20),
  avatar       text not null default '',
  role         text not null default 'member' check (role in ('owner', 'member')),
  joined_at    timestamptz not null default now(),
  primary key (family_id, user_id)
);
create index if not exists members_user_idx on public.members (user_id);
-- 얼굴 사진: 비어 있음 / 카카오·구글 프로필 사진 주소 / 내 구글 드라이브에 올린 사진 'gd:파일ID'
-- (예전에 Supabase에 올린 'sb:가족ID/avatars/내ID-시각.jpg'도 그대로 보여요)
alter table public.members alter column avatar set default '';
alter table public.members drop constraint if exists members_avatar_check;
-- v1의 이모지 얼굴(🙂 등)과 'img:' 사진은 새 규칙에 맞지 않아서 비워요 (이름 첫 글자로 보여요)
update public.members set avatar = ''
where not (
  avatar = ''
  or (char_length(avatar) <= 600 and avatar ~ '^https://([a-z0-9-]+\.)*(googleusercontent\.com|kakaocdn\.net|kakao\.com)/')
  or avatar ~ ('^sb:' || family_id::text || '/avatars/' || user_id::text || '-[0-9]+\.jpg$')
  or avatar ~ '^gd:[A-Za-z0-9_-]{10,200}$');
alter table public.members add constraint members_avatar_check check (
  avatar = ''
  or (char_length(avatar) <= 600 and avatar ~ '^https://([a-z0-9-]+\.)*(googleusercontent\.com|kakaocdn\.net|kakao\.com)/')
  or avatar ~ ('^sb:' || family_id::text || '/avatars/' || user_id::text || '-[0-9]+\.jpg$')
  or avatar ~ '^gd:[A-Za-z0-9_-]{10,200}$');
-- 관리자(owner)는 한 명, 부관리자(admin)는 여럿: 관리자가 부관리자를 정하고 빼요
alter table public.members drop constraint if exists members_role_check;
alter table public.members add constraint members_role_check check (role in ('owner', 'admin', 'member'));
-- 예전엔 관리자를 여러 명 둘 수 있었어요 → 앨범을 만든 사람(나갔으면 가장 먼저 들어온 관리자)만 관리자로 두고 나머지는 부관리자로
with keep as (
  select distinct on (m.family_id) m.family_id, m.user_id
  from public.members m join public.families f on f.id = m.family_id
  where m.role = 'owner'
  order by m.family_id, (m.user_id = f.created_by) desc, m.joined_at, m.user_id
)
update public.members m set role = 'admin'
from keep k
where m.family_id = k.family_id and m.role = 'owner' and m.user_id <> k.user_id;

-- ---------- 따로 보기 (관리자가 정해요) ----------
-- 가족 사이가 복잡할 때: 서로 다른 그룹에 넣은 사람끼리는 서로 안 보여요
-- (멤버 목록 · 올린 사진 · 댓글 · 리액션 · 소식 · 알림). 그룹에 넣지 않은 사람(공통 가족)과 관리자는 모두 보고 모두에게 보여요.
-- 그룹마다 초대 코드가 따로 있어서, 그 코드로 들어오면 처음부터 그 그룹이에요. 그룹 기념일(days)은 그 그룹과 공통 가족에게만 보여요.
-- 그룹 이름 · 초대 코드 · 누가 어느 그룹인지는 관리자만 봐요 (members 표는 그대로라서 예전 앱도 그대로 돼요)
create table if not exists public.circles (
  id          uuid primary key default gen_random_uuid(),
  family_id   uuid not null references public.families(id) on delete cascade,
  name        text not null check (char_length(name) between 1 and 20),
  invite_code text not null unique,
  days        jsonb not null default '[]',
  created_at  timestamptz not null default now()
);
create index if not exists circles_family_idx on public.circles (family_id);
alter table public.circles drop constraint if exists circles_days_check;
alter table public.circles add constraint circles_days_check check (public.valid_days(days));
create table if not exists public.circle_members (
  family_id uuid not null,
  user_id   uuid not null,
  circle_id uuid not null references public.circles(id) on delete cascade,
  primary key (family_id, user_id),
  foreign key (family_id, user_id) references public.members(family_id, user_id) on delete cascade
);
create index if not exists circle_members_circle_idx on public.circle_members (circle_id);
-- 관리자 메모: 멤버마다 관리자에게만 보이는 짧은 메모 (예: 이름이 같은 할아버지 두 분 → '새아버지')
create table if not exists public.member_notes (
  family_id uuid not null,
  user_id   uuid not null,
  note      text not null check (char_length(note) between 1 and 20),
  primary key (family_id, user_id),
  foreign key (family_id, user_id) references public.members(family_id, user_id) on delete cascade
);

create table if not exists public.posts (
  id         uuid primary key default gen_random_uuid(),
  family_id  uuid not null references public.families(id) on delete cascade,
  author_id  uuid not null default auth.uid(),
  caption    text not null default '' check (char_length(caption) <= 2000),
  taken_at   timestamptz not null default now(),
  -- [{ "path", "thumb", "orig"?, "w", "h", "ph", "dec", "origName"?, "origSize"?, "kind"?: "video", "dur"? }]
  -- 경로: Supabase 저장소면 '가족ID/게시물ID/0.jpg', 올린 사람의 구글 드라이브면 'gd:파일ID'
  -- 동영상은 path·thumb가 첫 장면 사진, orig가 동영상 파일이에요 (구글 드라이브에만)
  photos     jsonb not null check (jsonb_typeof(photos) = 'array'
                                   and jsonb_array_length(photos) between 1 and 10
                                   and pg_column_size(photos) < 20000),
  created_at timestamptz not null default now()
);
create index if not exists posts_family_created_idx on public.posts (family_id, created_at desc);
-- 날짜는 모두 올린 날 기준이라 찍은 날 색인은 쓰지 않아요
drop index if exists public.posts_family_taken_idx;

create table if not exists public.likes (
  post_id    uuid not null references public.posts(id) on delete cascade,
  user_id    uuid not null default auth.uid(),
  family_id  uuid not null references public.families(id) on delete cascade,
  created_at timestamptz not null default now(),
  primary key (post_id, user_id)
);
create index if not exists likes_family_created_idx on public.likes (family_id, created_at desc);

-- 올릴 때 고르는 것: 세로 사진 양옆 배경(흐리게 · 검은색 · 흰색) · 공개 범위(모든 멤버 · 관리자만)
alter table public.posts add column if not exists bg text not null default 'blur';
alter table public.posts drop constraint if exists posts_bg_check;
alter table public.posts add constraint posts_bg_check check (bg in ('blur', 'black', 'white'));
alter table public.posts add column if not exists visibility text not null default 'all';
alter table public.posts drop constraint if exists posts_visibility_check;
alter table public.posts add constraint posts_visibility_check check (visibility in ('all', 'owners'));
-- 리액션: 하트 말고도 몇 가지 (한 사람이 게시물마다 하나)
alter table public.likes add column if not exists emoji text not null default '❤️';
alter table public.likes drop constraint if exists likes_emoji_check;
alter table public.likes add constraint likes_emoji_check check (emoji in ('❤️', '😍', '😂', '👏', '🥹', '🙏'));

create table if not exists public.comments (
  id         uuid primary key default gen_random_uuid(),
  post_id    uuid not null references public.posts(id) on delete cascade,
  family_id  uuid not null references public.families(id) on delete cascade,
  author_id  uuid not null default auth.uid(),
  body       text not null check (char_length(body) between 1 and 1000),
  created_at timestamptz not null default now()
);
create index if not exists comments_post_idx on public.comments (post_id, created_at);
create index if not exists comments_family_created_idx on public.comments (family_id, created_at desc);

-- (예전) 앨범 하나를 관리자 드라이브에 연결하던 정보. 지금은 각자 드라이브(user_drives)를 써요
create table if not exists public.drive_tokens (
  family_id     uuid primary key references public.families(id) on delete cascade,
  refresh_token text not null,
  connected_by  uuid not null,
  updated_at    timestamptz not null default now()
);

-- ---------- 도우미 함수 ----------

create or replace function public.is_member(fid uuid)
returns boolean language sql stable security definer set search_path = public as $$
  select exists (select 1 from members where family_id = fid and user_id = auth.uid());
$$;

create or replace function public.is_owner(fid uuid)
returns boolean language sql stable security definer set search_path = public as $$
  select exists (select 1 from members where family_id = fid and user_id = auth.uid() and role = 'owner');
$$;

-- 관리자나 부관리자인가 (앨범을 관리하고 '관리자만' 게시물을 볼 수 있는 사람)
create or replace function public.is_admin(fid uuid)
returns boolean language sql stable security definer set search_path = public as $$
  select exists (select 1 from members where family_id = fid and user_id = auth.uid() and role in ('owner', 'admin'));
$$;

-- 따로 보기: 그 사람이 나에게 보이는지 (나 · 그룹이 없는 사람 · 같은 그룹이면 보여요. 서로 다른 그룹끼리만 안 보여요)
-- 앨범을 나간 사람의 예전 글은 그룹이 없어서 보여요
create or replace function public.can_see_member(fid uuid, other uuid)
returns boolean language sql stable security definer set search_path = public as $$
  select other is null or other = auth.uid() or not exists (
    select 1 from circle_members a
    join circle_members b on b.family_id = a.family_id and b.circle_id <> a.circle_id
    where a.family_id = fid and a.user_id = auth.uid() and b.user_id = other);
$$;

-- 이 게시물을 볼 수 있는지: 앨범 멤버이고, '관리자만' 게시물이면 관리자 · 부관리자나 올린 사람만,
-- 그리고 따로 보기로 올린 사람이 나에게 안 보이면 그 게시물도 안 보여요
create or replace function public.can_see_post(p_post uuid)
returns boolean language sql stable security definer set search_path = public as $$
  select exists (select 1 from posts p where p.id = p_post and public.is_member(p.family_id)
    and (p.visibility = 'all' or p.author_id = auth.uid() or public.is_admin(p.family_id))
    and public.can_see_member(p.family_id, p.author_id));
$$;

create or replace function public.is_member_path(path text)
returns boolean language sql stable security definer set search_path = public as $$
  select exists (select 1 from members
                 where family_id::text = split_part(path, '/', 1) and user_id = auth.uid());
$$;

create or replace function public.is_owner_path(path text)
returns boolean language sql stable security definer set search_path = public as $$
  select exists (select 1 from members
                 where family_id::text = split_part(path, '/', 1) and user_id = auth.uid() and role in ('owner', 'admin'));
$$;

-- 익명(로그인 안 한) 사용자인가?
create or replace function public.is_guest()
returns boolean language sql stable as $$
  select coalesce((auth.jwt() ->> 'is_anonymous')::boolean, false);
$$;

-- 헷갈리는 글자(0/O, 1/I)를 뺀 8자리 초대 코드
create or replace function public.gen_invite_code()
returns text language plpgsql volatile as $$
declare
  alphabet constant text := 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789';
  b bytea;
  idx int[] := array[0, 1, 2, 3, 4, 5, 10, 11];
  code text;
  i int;
begin
  -- 앨범 코드와 따로 보기 그룹 코드가 서로 겹치지 않게 (겹치면 다시 만들어요)
  for tries in 1..20 loop
    b := uuid_send(gen_random_uuid());
    code := '';
    foreach i in array idx loop
      code := code || substr(alphabet, 1 + (get_byte(b, i) % 32), 1);
    end loop;
    if not exists (select 1 from public.families f where f.invite_code = code) then
      if to_regclass('public.circles') is null then return code; end if;
      if not exists (select 1 from public.circles c where c.invite_code = code) then return code; end if;
    end if;
  end loop;
  return code;
end $$;

create or replace function public.fill_family_from_post()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  select family_id into new.family_id from posts where id = new.post_id;
  return new;
end $$;

drop trigger if exists likes_fill_family on public.likes;
create trigger likes_fill_family before insert on public.likes
  for each row execute function public.fill_family_from_post();
drop trigger if exists comments_fill_family on public.comments;
create trigger comments_fill_family before insert on public.comments
  for each row execute function public.fill_family_from_post();

-- 게시물의 사진 경로는 반드시 자기 게시물 폴더(또는 구글 드라이브 파일)여야 해요
create or replace function public.check_post_photos()
returns trigger language plpgsql set search_path = public as $$
declare
  pre text := new.family_id::text || '/' || new.id::text || '/';
  drv text := '^(drive|gd):[A-Za-z0-9_-]{10,200}$';
begin
  if exists (
    select 1 from jsonb_array_elements(new.photos) x
    where jsonb_typeof(x) <> 'object'
       or not (coalesce(x->>'path', '') ~ ('^' || pre || '[0-9]+\.jpg$') or coalesce(x->>'path', '') ~ drv)
       or not (coalesce(x->>'thumb', '') ~ ('^' || pre || '[0-9]+_t\.jpg$') or coalesce(x->>'thumb', '') ~ drv)
       or (x ? 'orig' and not (coalesce(x->>'orig', '') ~ ('^' || pre || '[0-9]+_o\.(jpg|png|webp|heic|heif)$')
                              or coalesce(x->>'orig', '') ~ drv))
       -- 동영상: 파일은 구글 드라이브에만, 길이는 숫자로
       or (x ? 'kind' and (x->>'kind' <> 'video' or coalesce(x->>'orig', '') !~ '^gd:[A-Za-z0-9_-]{10,200}$'))
       or (x ? 'dur' and jsonb_typeof(x->'dur') <> 'number')
       -- 사진마다 쓴 글: 300자까지
       or (x ? 'cap' and (jsonb_typeof(x->'cap') <> 'string' or char_length(x->>'cap') > 300))
  ) then
    raise exception 'bad_photo_path';
  end if;
  -- 새 게시물은 구글 드라이브 파일만 (예전 게시물은 그대로 둬요)
  if tg_op = 'INSERT' and exists (
    select 1 from jsonb_array_elements(new.photos) x
    where coalesce(x->>'path', '') !~ '^gd:' or coalesce(x->>'thumb', '') !~ '^gd:'
       or (x ? 'orig' and coalesce(x->>'orig', '') !~ '^gd:')
  ) then
    raise exception 'drive_only';
  end if;
  return new;
end $$;
drop trigger if exists posts_check_photos on public.posts;
create trigger posts_check_photos before insert or update of photos, family_id on public.posts
  for each row execute function public.check_post_photos();

-- ---------- 앱에서 부르는 기능(RPC) ----------

-- 새 앨범 만들기 (카카오·구글로 로그인한 사람만).
-- 처음 하나는 누구나, 그 다음부터는 이미 어떤 앨범의 가족인 사람만 (주소를 우연히 안 낯선 사람이 저장공간을 못 쓰게)
create or replace function public.create_family(
  p_name text, p_baby_name text, p_baby_birthday date, p_display_name text, p_avatar text)
returns public.families language plpgsql security definer set search_path = public as $$
declare
  f public.families;
  tries int := 0;
begin
  if auth.uid() is null or is_guest() then
    raise exception 'not_signed_in';
  end if;
  if exists (select 1 from families)
     and not exists (select 1 from members where user_id = auth.uid()) then
    raise exception 'create_not_allowed';
  end if;
  loop
    begin
      insert into families (name, baby_name, baby_birthday, invite_code, created_by)
      values (p_name, coalesce(p_baby_name, ''), p_baby_birthday, gen_invite_code(), auth.uid())
      returning * into f;
      exit;
    exception when unique_violation then
      tries := tries + 1;
      if tries > 5 then raise; end if;
    end;
  end loop;
  insert into members (family_id, user_id, display_name, avatar, role)
  values (f.id, auth.uid(), p_display_name, coalesce(p_avatar, ''), 'owner');
  return f;
end $$;

-- 돌려주는 칸이 바뀌면 먼저 지워야 해요 (앨범 종류 kind 추가)
drop function if exists public.invite_info(text);
create function public.invite_info(p_code text)
returns table (name text, baby_name text, kind text) language sql stable security definer set search_path = public as $$
  -- 앨범 초대 코드, 또는 따로 보기 그룹의 초대 코드
  -- 아이 이름: 쌍둥이 · 형제면 모두 ('도경 & 도윤'), 이름이 없으면 태명
  with c as (select upper(regexp_replace(coalesce(p_code, ''), '[^A-Za-z0-9]', '', 'g')) as code)
  select f.name,
         coalesce(nullif((select string_agg(coalesce(nullif(btrim(x->>'name'), ''), btrim(x->>'nickname')), ' & ' order by i)
                          from jsonb_array_elements(case when jsonb_typeof(f.children) = 'array' then f.children else '[]'::jsonb end) with ordinality as k(x, i)
                          where coalesce(nullif(btrim(x->>'name'), ''), btrim(x->>'nickname')) <> ''), ''), f.baby_name),
         f.kind
  from families f, c
  where f.invite_code = c.code or f.id = (select ci.family_id from circles ci where ci.invite_code = c.code);
$$;

create or replace function public.join_family(p_code text, p_display_name text, p_avatar text)
returns public.families language plpgsql security definer set search_path = public as $$
declare
  f public.families;
  code text := upper(regexp_replace(coalesce(p_code, ''), '[^A-Za-z0-9]', '', 'g'));
  cid uuid;
  added int;
begin
  if auth.uid() is null or is_guest() then
    raise exception 'not_signed_in';
  end if;
  select * into f from families where invite_code = code;
  -- 따로 보기 그룹의 초대 코드면 그 앨범, 그리고 처음부터 그 그룹으로 (잠깐이라도 다른 그룹이 보이지 않게)
  if not found then
    select ci.id into cid from circles ci where ci.invite_code = code;
    if cid is not null then select * into f from families where id = (select family_id from circles where id = cid); end if;
  end if;
  if f.id is null then
    raise exception 'invalid_code';
  end if;
  insert into members (family_id, user_id, display_name, avatar, role)
  values (f.id, auth.uid(), p_display_name, coalesce(p_avatar, ''), 'member')
  on conflict (family_id, user_id) do nothing;
  get diagnostics added = row_count;
  if added > 0 and cid is not null then
    insert into circle_members (family_id, user_id, circle_id) values (f.id, auth.uid(), cid) on conflict do nothing;
  end if;
  return f;
end $$;

create or replace function public.reset_invite_code(p_family uuid)
returns text language plpgsql security definer set search_path = public as $$
declare
  new_code text;
begin
  if not is_admin(p_family) then raise exception 'not_owner'; end if;
  update families set invite_code = gen_invite_code() where id = p_family returning invite_code into new_code;
  return new_code;
end $$;

-- 부관리자로 정하기 · 빼기 (관리자만). 예전 앱의 '관리자로 지정'은 이제 부관리자로 정해요
create or replace function public.set_member_role(p_family uuid, p_user uuid, p_role text)
returns void language plpgsql security definer set search_path = public as $$
begin
  if not is_owner(p_family) then raise exception 'not_owner'; end if;
  if p_role = 'owner' then p_role := 'admin'; end if;
  if p_role not in ('admin', 'member') then raise exception 'bad_role'; end if;
  if p_user = auth.uid() then raise exception 'last_owner'; end if;
  update members set role = p_role where family_id = p_family and user_id = p_user and role <> 'owner';
end $$;

-- 관리자 넘기기 (관리자만): 받은 사람이 관리자, 나는 부관리자가 돼요
create or replace function public.transfer_owner(p_family uuid, p_user uuid)
returns void language plpgsql security definer set search_path = public as $$
begin
  if not is_owner(p_family) then raise exception 'not_owner'; end if;
  if p_user = auth.uid() then raise exception 'bad_user'; end if;
  update members set role = 'owner' where family_id = p_family and user_id = p_user;
  if not found then raise exception 'not_member'; end if;
  update members set role = 'admin' where family_id = p_family and user_id = auth.uid();
  -- 관리자는 모두를 봐야 해서 따로 보기 그룹에서 빠져요 (자기에게 붙은 관리자 메모도 지워요)
  delete from circle_members where family_id = p_family and user_id = p_user;
  delete from member_notes where family_id = p_family and user_id = p_user;
end $$;

-- 게시물 공개 범위 바꾸기 (모든 멤버 ↔ 관리자만): 올린 사람이나 관리자 · 부관리자
create or replace function public.set_post_visibility(p_post uuid, p_visibility text)
returns void language plpgsql security definer set search_path = public as $$
declare
  p public.posts;
begin
  if p_visibility not in ('all', 'owners') then raise exception 'bad_visibility'; end if;
  select * into p from posts where id = p_post;
  if not found or not public.can_see_post(p_post) then raise exception 'not_found'; end if;
  if p.author_id <> auth.uid() and not is_admin(p.family_id) then raise exception 'not_owner'; end if;
  update posts set visibility = p_visibility where id = p_post;
end $$;

-- 멤버 내보내기 (관리자 · 부관리자) — 같은 링크로 다시 못 들어오게 초대 코드도 바꿔요
-- 부관리자는 일반 멤버만 내보낼 수 있어요 (관리자 · 다른 부관리자는 안 돼요)
create or replace function public.remove_member(p_family uuid, p_user uuid)
returns text language plpgsql security definer set search_path = public as $$
declare
  new_code text;
  cid uuid;
begin
  if not is_admin(p_family) then raise exception 'not_owner'; end if;
  if p_user = auth.uid() then raise exception 'use_leave'; end if;
  if not is_owner(p_family)
     and exists (select 1 from members where family_id = p_family and user_id = p_user and role <> 'member') then
    raise exception 'not_owner';
  end if;
  select circle_id into cid from circle_members where family_id = p_family and user_id = p_user;
  delete from members where family_id = p_family and user_id = p_user;
  update families set invite_code = gen_invite_code() where id = p_family returning invite_code into new_code;
  -- 따로 보기 그룹 초대 코드로 들어왔던 사람이면 그 코드도 바꿔요
  if cid is not null then update circles set invite_code = gen_invite_code() where id = cid; end if;
  return new_code;
end $$;

-- ---------- 따로 보기 그룹 다루기 (관리자만) ----------
create or replace function public.create_circle(p_family uuid, p_name text)
returns public.circles language plpgsql security definer set search_path = public as $$
declare
  c public.circles;
  tries int := 0;
begin
  if not is_owner(p_family) then raise exception 'not_owner'; end if;
  if (select count(*) from circles where family_id = p_family) >= 10 then raise exception 'too_many_circles'; end if;
  loop
    begin
      insert into circles (family_id, name, invite_code) values (p_family, btrim(p_name), gen_invite_code()) returning * into c;
      exit;
    exception when unique_violation then
      tries := tries + 1;
      if tries > 5 then raise; end if;
    end;
  end loop;
  return c;
end $$;

create or replace function public.rename_circle(p_circle uuid, p_name text)
returns void language plpgsql security definer set search_path = public as $$
begin
  update circles set name = btrim(p_name) where id = p_circle and is_owner(family_id);
  if not found then raise exception 'not_owner'; end if;
end $$;

-- 그룹을 지우면 그 그룹 사람은 공통 가족이 돼요 (모두에게 보여요)
create or replace function public.delete_circle(p_circle uuid)
returns void language plpgsql security definer set search_path = public as $$
begin
  delete from circles where id = p_circle and is_owner(family_id);
  if not found then raise exception 'not_owner'; end if;
end $$;

create or replace function public.reset_circle_invite(p_circle uuid)
returns text language plpgsql security definer set search_path = public as $$
declare
  new_code text;
begin
  update circles set invite_code = gen_invite_code() where id = p_circle and is_owner(family_id) returning invite_code into new_code;
  if new_code is null then raise exception 'not_owner'; end if;
  return new_code;
end $$;

-- 멤버를 그룹에 넣거나(p_circle) 빼기(null). 관리자는 모두를 봐야 해서 넣을 수 없어요
create or replace function public.set_member_circle(p_family uuid, p_user uuid, p_circle uuid)
returns void language plpgsql security definer set search_path = public as $$
begin
  if not is_owner(p_family) then raise exception 'not_owner'; end if;
  if not exists (select 1 from members where family_id = p_family and user_id = p_user) then raise exception 'not_member'; end if;
  if exists (select 1 from members where family_id = p_family and user_id = p_user and role = 'owner') then raise exception 'owner_no_circle'; end if;
  if p_circle is null then
    delete from circle_members where family_id = p_family and user_id = p_user;
    return;
  end if;
  if not exists (select 1 from circles where id = p_circle and family_id = p_family) then raise exception 'not_found'; end if;
  insert into circle_members (family_id, user_id, circle_id) values (p_family, p_user, p_circle)
  on conflict (family_id, user_id) do update set circle_id = excluded.circle_id;
  -- 앨범 사진(커버)이 이 사람이 올린 사진이면 비워요 (앨범 사진은 모두에게 보여서)
  update families f set cover = '' where f.id = p_family and f.cover <> '' and exists (
    select 1 from posts p, jsonb_array_elements(p.photos) ph
    where p.family_id = p_family and p.author_id = p_user and f.cover in (ph->>'thumb', ph->>'path'));
end $$;

-- 그룹에 없는 멤버(공통 가족): 이 사람들이 올린 사진만 앨범 사진(커버)으로 고를 수 있어요 (모두에게 보여서)
-- 나에게 보이는 사람만 돌려줘요
create or replace function public.common_members(p_family uuid)
returns setof uuid language sql stable security definer set search_path = public as $$
  select m.user_id from members m
  where m.family_id = p_family and public.is_member(p_family)
    and not exists (select 1 from circle_members c where c.family_id = m.family_id and c.user_id = m.user_id);
$$;

-- 관리자 메모 쓰기 · 지우기(빈칸) — 관리자만
create or replace function public.set_member_note(p_family uuid, p_user uuid, p_note text)
returns void language plpgsql security definer set search_path = public as $$
declare
  n text := btrim(coalesce(p_note, ''));
begin
  if not is_owner(p_family) then raise exception 'not_owner'; end if;
  if not exists (select 1 from members where family_id = p_family and user_id = p_user) then raise exception 'not_member'; end if;
  if n = '' then
    delete from member_notes where family_id = p_family and user_id = p_user;
    return;
  end if;
  insert into member_notes (family_id, user_id, note) values (p_family, p_user, left(n, 20))
  on conflict (family_id, user_id) do update set note = excluded.note;
end $$;

-- 그룹 기념일 저장 (관리자만)
create or replace function public.set_circle_days(p_circle uuid, p_days jsonb)
returns void language plpgsql security definer set search_path = public as $$
begin
  update circles set days = coalesce(p_days, '[]') where id = p_circle and is_owner(family_id);
  if not found then raise exception 'not_owner'; end if;
end $$;

-- 나에게 보이는 그룹 기념일: 그룹이 없으면(공통 가족 · 관리자) 모든 그룹 것, 그룹이 있으면 내 그룹 것만
-- (그룹 이름 · 초대 코드는 돌려주지 않아요)
create or replace function public.circle_days(p_family uuid)
returns table (circle_id uuid, days jsonb) language sql stable security definer set search_path = public as $$
  select c.id, c.days from circles c
  where c.family_id = p_family and public.is_member(p_family) and jsonb_array_length(c.days) > 0
    and coalesce(c.id = (select m.circle_id from circle_members m where m.family_id = p_family and m.user_id = auth.uid()), true);
$$;

-- 내가 초대할 때 쓰는 코드: 따로 보기 그룹에 있으면 그 그룹 코드(초대받은 사람도 같은 그룹으로), 아니면 앨범 코드
create or replace function public.my_invite_code(p_family uuid)
returns text language sql stable security definer set search_path = public as $$
  select coalesce(
    (select c.invite_code from circle_members m join circles c on c.id = m.circle_id
     where m.family_id = p_family and m.user_id = auth.uid()),
    (select f.invite_code from families f where f.id = p_family and public.is_member(p_family)));
$$;

-- 저장공간 사용량 (Supabase 저장소, 프로젝트 전체 — 앨범 가족만)
create or replace function public.storage_usage()
returns bigint language plpgsql stable security definer set search_path = public as $$
begin
  if not exists (select 1 from members where user_id = auth.uid()) then raise exception 'not_member'; end if;
  return (select coalesce(sum((metadata->>'size')::bigint), 0)::bigint from storage.objects where bucket_id = 'photos');
end $$;

-- 오래된 원본을 게시물 정보에서 빼기 (관리자만). 뺀 경로를 돌려줘요
drop function if exists public.forget_originals(uuid, text[]);
create function public.forget_originals(p_family uuid, p_paths text[])
returns text[] language plpgsql security definer set search_path = public as $$
declare
  cleared text[];
begin
  if not is_owner(p_family) then raise exception 'not_owner'; end if;
  select coalesce(array_agg(x->>'orig'), '{}') into cleared
  from posts p, jsonb_array_elements(p.photos) x
  where p.family_id = p_family and x->>'orig' = any(p_paths);
  update posts p set photos = (
    select jsonb_agg(case when t.ph->>'orig' = any(p_paths) then t.ph - 'orig' - 'origName' - 'origSize' else t.ph end
                     order by t.i)
    from jsonb_array_elements(p.photos) with ordinality as t(ph, i))
  where p.family_id = p_family
    and exists (select 1 from jsonb_array_elements(p.photos) x where x->>'orig' = any(p_paths));
  return cleared;
end $$;

-- 앨범을 지울 때: 이 앨범 폴더 안의 Supabase 파일 전부 (관리자만)
create or replace function public.family_files(p_family uuid)
returns text[] language plpgsql stable security definer set search_path = public as $$
begin
  if not is_owner(p_family) then raise exception 'not_owner'; end if;
  return (select coalesce(array_agg(o.name), '{}') from storage.objects o
          where o.bucket_id = 'photos' and o.name like p_family::text || '/%');
end $$;

-- 게시물을 지우면, 그 사진을 앨범 사진으로 쓰고 있었을 때 비워요
create or replace function public.clear_cover_on_post_delete()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  update families f set cover = ''
  where f.id = old.family_id and f.cover <> ''
    and (f.cover like old.family_id::text || '/' || old.id::text || '/%'
         or f.cover in (select x->>'thumb' from jsonb_array_elements(old.photos) x));
  return null;
end $$;
drop trigger if exists posts_clear_cover on public.posts;
create trigger posts_clear_cover after delete on public.posts
  for each row execute function public.clear_cover_on_post_delete();

-- 관리자가 나가면(계정 삭제 포함) 가장 먼저 들어온 부관리자가, 부관리자가 없으면 가장 먼저 들어온 멤버가 관리자가 돼요
create or replace function public.keep_an_owner()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  if old.role = 'owner'
     and exists (select 1 from families where id = old.family_id)
     and not exists (select 1 from members where family_id = old.family_id and role = 'owner') then
    update members set role = 'owner'
    where (family_id, user_id) = (select family_id, user_id from members
                                  where family_id = old.family_id order by (role = 'admin') desc, joined_at limit 1);
    -- 새 관리자는 모두를 봐야 해서 따로 보기 그룹에서 빠져요
    delete from circle_members c using members m
    where m.family_id = old.family_id and m.role = 'owner' and c.family_id = m.family_id and c.user_id = m.user_id;
    delete from member_notes n using members m
    where m.family_id = old.family_id and m.role = 'owner' and n.family_id = m.family_id and n.user_id = m.user_id;
  end if;
  return null;
end $$;
drop trigger if exists members_keep_owner on public.members;
create trigger members_keep_owner after delete on public.members
  for each row execute function public.keep_an_owner();

-- 계정을 지우기 전에 (나 혼자 있는 앨범을 지우기 전에) 막히는 게 있는지: 없으면 null
-- 다른 가족이 있고 내가 관리자인 앨범이 내 구글 드라이브를 쓰고 있으면 'drive_connected'
create or replace function public.delete_account_check()
returns text language sql stable security definer set search_path = public as $$
  select case when exists (
    select 1 from drive_tokens t
    join members m on m.family_id = t.family_id and m.user_id = t.connected_by and m.role = 'owner'
    where t.connected_by = auth.uid()
      and exists (select 1 from members o where o.family_id = t.family_id and o.user_id <> t.connected_by)
  ) then 'drive_connected' end
$$;

-- 계정을 지우면 내 구글 드라이브 연결이 풀리는 앨범들 (이제 관리자가 아니거나 나간 앨범)
-- 그 앨범의 드라이브 사진은 가족이 더 이상 볼 수 없게 돼요 → 지우기 전에 알려 줘요
create or replace function public.drive_links_to_release()
returns setof text language sql stable security definer set search_path = public as $$
  select f.name from drive_tokens t join families f on f.id = t.family_id
  where t.connected_by = auth.uid()
    and not exists (select 1 from members m where m.family_id = t.family_id and m.user_id = auth.uid() and m.role = 'owner')
  order by f.name
$$;

-- 계정 삭제: 나 혼자 있는 앨범은 앱에서 먼저 지워야 해요 (사진 파일 정리)
-- 올린 사진·댓글은 가족 앨범에 남아요
create or replace function public.delete_account()
returns void language plpgsql security definer set search_path = public as $$
begin
  if auth.uid() is null then raise exception 'not_signed_in'; end if;
  if exists (select 1 from members m where m.user_id = auth.uid()
             and not exists (select 1 from members o where o.family_id = m.family_id and o.user_id <> m.user_id)) then
    raise exception 'sole_member';
  end if;
  -- 내가 관리자로 있는 앨범이 내 구글 드라이브를 쓰고 있으면 먼저 연결을 끊어야 해요
  if public.delete_account_check() is not null then
    raise exception 'drive_connected';
  end if;
  -- 이미 나갔거나 관리자가 아닌 앨범에 남은 내 드라이브 연결은 여기서 끊어요 (지운 사람의 드라이브를 계속 쓰지 않게)
  update families set storage = 'supabase', drive_email = null
    where id in (select family_id from drive_tokens where connected_by = auth.uid());
  delete from drive_tokens where connected_by = auth.uid();
  delete from likes where user_id = auth.uid();
  delete from auth.users where id = auth.uid();
end $$;

-- ---------- 각자 구글 드라이브 ----------
-- 사진·동영상은 올린 사람의 구글 드라이브 'Pastel Memories/앨범이름' 폴더에 앱이 바로 올려요 (게시물에는 'gd:파일ID')
-- 연결 정보(갱신 토큰)는 서버 기능(Edge Function)만 읽어요. folders: { 앨범ID: { "id": 폴더, "small": 앱용 작은 사진 폴더 } }
create table if not exists public.user_drives (
  user_id       uuid primary key references auth.users(id) on delete cascade,
  refresh_token text not null,
  email         text,
  root_folder   text,
  folders       jsonb not null default '{}',
  updated_at    timestamptz not null default now()
);

-- 내 드라이브 연결 상태 (토큰은 빼고): 연결 안 했으면 빈 결과
create or replace function public.my_drive()
returns table (email text, root_folder text) language sql stable security definer set search_path = public as $$
  select d.email, d.root_folder from user_drives d where d.user_id = auth.uid()
$$;

-- ---------- 알림 ----------
-- 휴대폰마다 하나 (같은 휴대폰에서 다른 계정으로 바꾸면 새 계정으로 옮겨요). prefs: 새 사진 · 댓글 · 기념일·추억
create table if not exists public.push_subs (
  endpoint   text primary key check (endpoint ~ '^https://' and char_length(endpoint) < 1000),
  user_id    uuid not null references auth.users(id) on delete cascade,
  p256dh     text not null check (char_length(p256dh) < 200),
  auth       text not null check (char_length(auth) < 100),
  prefs      jsonb not null default '{"post": true, "comment": true, "daily": true}',
  created_at timestamptz not null default now()
);
create index if not exists push_subs_user_idx on public.push_subs (user_id);

create or replace function public.save_push(p_endpoint text, p_p256dh text, p_auth text, p_prefs jsonb)
returns void language plpgsql security definer set search_path = public as $$
begin
  if auth.uid() is null then raise exception 'not_signed_in'; end if;
  if jsonb_typeof(p_prefs) <> 'object' or pg_column_size(p_prefs) > 400 then raise exception 'bad_prefs'; end if;
  delete from push_subs where endpoint = p_endpoint and user_id <> auth.uid();
  insert into push_subs (endpoint, user_id, p256dh, auth, prefs) values (p_endpoint, auth.uid(), p_p256dh, p_auth, p_prefs)
  on conflict (endpoint) do update set p256dh = excluded.p256dh, auth = excluded.auth, prefs = excluded.prefs;
end $$;

create or replace function public.drop_push(p_endpoint text)
returns void language sql security definer set search_path = public as $$
  delete from push_subs where endpoint = p_endpoint and user_id = auth.uid();
$$;

create or replace function public.my_push(p_endpoint text)
returns jsonb language sql stable security definer set search_path = public as $$
  select prefs from push_subs where endpoint = p_endpoint and user_id = auth.uid();
$$;

-- 서버 기능이 쓰는 열쇠(알림 서명 키, 매일 알림 비밀값)와 보낸 기록 — 앱에서는 못 읽어요
create table if not exists public.app_keys (name text primary key, value jsonb not null);
insert into public.app_keys (name, value) values ('cron', to_jsonb(replace(gen_random_uuid()::text || gen_random_uuid()::text, '-', '')))
  on conflict (name) do nothing;
create table if not exists public.push_sent (key text primary key, at timestamptz not null default now());

-- N년 전 오늘 (올린 날 기준, 오늘 이전 해들)
create or replace function public.on_this_day(p_family uuid, p_month int, p_day int, p_tz text default 'Asia/Seoul')
returns setof public.posts language sql stable set search_path = public as $$
  select p.* from posts p
  where p.family_id = p_family
    and extract(month from p.created_at at time zone p_tz) = p_month
    and extract(day from p.created_at at time zone p_tz) = p_day
    and (p.created_at at time zone p_tz)::date < (now() at time zone p_tz)::date
  order by p.created_at desc limit 200
$$;

-- ---------- 접근 권한 ----------

alter table public.families     enable row level security;
alter table public.members      enable row level security;
alter table public.posts        enable row level security;
alter table public.likes        enable row level security;
alter table public.comments     enable row level security;
alter table public.drive_tokens enable row level security;
alter table public.user_drives  enable row level security;
alter table public.push_subs    enable row level security;
alter table public.app_keys     enable row level security;
alter table public.push_sent    enable row level security;
alter table public.circles        enable row level security;
alter table public.circle_members enable row level security;
alter table public.member_notes   enable row level security;

revoke all on public.circles, public.circle_members, public.member_notes from anon, authenticated;
-- 따로 보기: 그룹 이름 · 초대 코드 · 누가 어느 그룹인지는 관리자만 읽어요 (바꾸기는 위의 기능으로만)
grant select on public.circles, public.circle_members, public.member_notes to authenticated;
revoke all on public.families, public.members, public.posts, public.likes, public.comments, public.drive_tokens,
  public.user_drives, public.push_subs, public.app_keys, public.push_sent
  from anon, authenticated;

grant select, delete on public.families to authenticated;
grant update (name, baby_name, baby_birthday, storage, cover, children, bio, kind, since, days) on public.families to authenticated;
grant select, delete on public.members to authenticated;
grant update (display_name, avatar) on public.members to authenticated;
grant select, delete on public.posts to authenticated;
grant insert (id, family_id, caption, taken_at, photos, bg, visibility) on public.posts to authenticated;
grant update (caption, taken_at, bg, visibility) on public.posts to authenticated;
grant select, insert, delete on public.likes to authenticated;
grant update (emoji) on public.likes to authenticated;
grant select, insert, delete on public.comments to authenticated;
-- drive_tokens · user_drives · push_subs · app_keys · push_sent: 앱은 표를 직접 못 써요 (위의 기능으로만)

revoke execute on function
  public.is_member(uuid), public.is_owner(uuid), public.is_admin(uuid), public.can_see_post(uuid), public.is_member_path(text), public.is_owner_path(text), public.is_guest(),
  public.gen_invite_code(), public.create_family(text, text, date, text, text), public.invite_info(text),
  public.join_family(text, text, text), public.reset_invite_code(uuid), public.set_member_role(uuid, uuid, text),
  public.transfer_owner(uuid, uuid), public.set_post_visibility(uuid, text),
  public.can_see_member(uuid, uuid), public.create_circle(uuid, text), public.rename_circle(uuid, text), public.delete_circle(uuid),
  public.reset_circle_invite(uuid), public.set_member_circle(uuid, uuid, uuid), public.set_circle_days(uuid, jsonb), public.circle_days(uuid),
  public.my_invite_code(uuid), public.common_members(uuid), public.set_member_note(uuid, uuid, text),
  public.remove_member(uuid, uuid), public.storage_usage(), public.forget_originals(uuid, text[]),
  public.family_files(uuid), public.check_post_photos(), public.clear_cover_on_post_delete(), public.keep_an_owner(),
  public.delete_account_check(), public.drive_links_to_release(), public.delete_account(),
  public.my_drive(), public.save_push(text, text, text, jsonb), public.drop_push(text), public.my_push(text),
  public.on_this_day(uuid, int, int, text)
  from public, anon;
grant execute on function
  public.is_member(uuid), public.is_owner(uuid), public.is_admin(uuid), public.can_see_post(uuid), public.is_member_path(text), public.is_owner_path(text), public.is_guest(),
  public.create_family(text, text, date, text, text), public.invite_info(text),
  public.join_family(text, text, text), public.reset_invite_code(uuid), public.set_member_role(uuid, uuid, text),
  public.transfer_owner(uuid, uuid), public.set_post_visibility(uuid, text),
  public.can_see_member(uuid, uuid), public.create_circle(uuid, text), public.rename_circle(uuid, text), public.delete_circle(uuid),
  public.reset_circle_invite(uuid), public.set_member_circle(uuid, uuid, uuid), public.set_circle_days(uuid, jsonb), public.circle_days(uuid),
  public.my_invite_code(uuid), public.common_members(uuid), public.set_member_note(uuid, uuid, text),
  public.remove_member(uuid, uuid), public.storage_usage(), public.forget_originals(uuid, text[]),
  public.family_files(uuid), public.delete_account_check(), public.drive_links_to_release(), public.delete_account(),
  public.my_drive(), public.save_push(text, text, text, jsonb), public.drop_push(text), public.my_push(text),
  public.on_this_day(uuid, int, int, text)
  to authenticated;

drop policy if exists families_select on public.families;
create policy families_select on public.families for select to authenticated using (public.is_member(id));
drop policy if exists families_update on public.families;
create policy families_update on public.families for update to authenticated
  using (public.is_admin(id)) with check (public.is_admin(id));
drop policy if exists families_delete on public.families;
create policy families_delete on public.families for delete to authenticated using (public.is_owner(id));

drop policy if exists members_select on public.members;
create policy members_select on public.members for select to authenticated
  using (public.is_member(family_id) and public.can_see_member(family_id, user_id));
drop policy if exists members_update on public.members;
create policy members_update on public.members for update to authenticated
  using (user_id = auth.uid()) with check (user_id = auth.uid());
drop policy if exists members_delete on public.members;
create policy members_delete on public.members for delete to authenticated
  using (user_id = auth.uid() or public.is_owner(family_id) or (public.is_admin(family_id) and role = 'member'));

drop policy if exists posts_select on public.posts;
create policy posts_select on public.posts for select to authenticated
  using (public.is_member(family_id) and (visibility = 'all' or author_id = auth.uid() or public.is_admin(family_id))
         and public.can_see_member(family_id, author_id));
drop policy if exists posts_insert on public.posts;
create policy posts_insert on public.posts for insert to authenticated
  with check (author_id = auth.uid() and public.is_member(family_id));
drop policy if exists posts_update on public.posts;
create policy posts_update on public.posts for update to authenticated
  using (author_id = auth.uid()) with check (author_id = auth.uid());
drop policy if exists posts_delete on public.posts;
create policy posts_delete on public.posts for delete to authenticated
  using (author_id = auth.uid() or public.is_admin(family_id));

drop policy if exists likes_select on public.likes;
create policy likes_select on public.likes for select to authenticated
  using (public.is_member(family_id) and public.can_see_post(post_id) and public.can_see_member(family_id, user_id));
drop policy if exists likes_insert on public.likes;
create policy likes_insert on public.likes for insert to authenticated
  with check (user_id = auth.uid() and public.is_member(family_id) and public.can_see_post(post_id));
-- 리액션 바꾸기 (❤️ → 😂)
drop policy if exists likes_update on public.likes;
create policy likes_update on public.likes for update to authenticated
  using (user_id = auth.uid()) with check (user_id = auth.uid() and public.can_see_post(post_id));
drop policy if exists likes_delete on public.likes;
create policy likes_delete on public.likes for delete to authenticated using (user_id = auth.uid());

drop policy if exists comments_select on public.comments;
create policy comments_select on public.comments for select to authenticated
  using (public.is_member(family_id) and public.can_see_post(post_id) and public.can_see_member(family_id, author_id));
drop policy if exists comments_insert on public.comments;
create policy comments_insert on public.comments for insert to authenticated
  with check (author_id = auth.uid() and public.is_member(family_id) and public.can_see_post(post_id));
drop policy if exists circles_select on public.circles;
create policy circles_select on public.circles for select to authenticated using (public.is_owner(family_id));
drop policy if exists circle_members_select on public.circle_members;
create policy circle_members_select on public.circle_members for select to authenticated using (public.is_owner(family_id));
drop policy if exists member_notes_select on public.member_notes;
-- 메모는 관리자 · 부관리자가 봐요 (붙이고 고치는 건 관리자만)
create policy member_notes_select on public.member_notes for select to authenticated using (public.is_admin(family_id));

drop policy if exists comments_delete on public.comments;
create policy comments_delete on public.comments for delete to authenticated
  using (author_id = auth.uid() or public.is_admin(family_id));

-- ---------- 예전 사진 저장소 (Supabase) ----------
-- 예전에 올린 사진을 보고 지울 수만 있어요. 새 사진·동영상은 각자의 구글 드라이브에 올려요

insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('photos', 'photos', false, 31457280,
        array['image/jpeg', 'image/png', 'image/webp', 'image/heic', 'image/heif'])
on conflict (id) do update
  set public = false, file_size_limit = excluded.file_size_limit, allowed_mime_types = excluded.allowed_mime_types;

drop policy if exists photos_select on storage.objects;
create policy photos_select on storage.objects for select to authenticated
  using (bucket_id = 'photos' and public.is_member_path(name));
drop policy if exists photos_insert on storage.objects;
drop policy if exists photos_delete on storage.objects;
create policy photos_delete on storage.objects for delete to authenticated
  using (bucket_id = 'photos' and (owner_id = auth.uid()::text or public.is_owner_path(name)));

-- 데이터베이스가 쉬지 않게 (Supabase 무료는 7일 동안 아무도 안 쓰면 잠들어요): GitHub이 며칠마다 불러요. 아무 데이터도 안 보여 줘요
create or replace function public.ping() returns integer language sql stable as 'select 1';
revoke all on function public.ping() from public;
grant execute on function public.ping() to anon, authenticated;

-- 게시물 글 고치기 (사진마다 쓴 글 포함): 올린 사람만
-- 글이 하나뿐이면 게시물 글(caption)로, 둘 이상이면 사진마다(photos[].cap) 저장해요
create or replace function public.set_post_captions(p_post uuid, p_caption text, p_caps text[])
returns jsonb language plpgsql security definer set search_path = public as $$
declare r public.posts;
begin
  select * into r from posts where id = p_post for update;
  if r.id is null or r.author_id is distinct from auth.uid() then raise exception 'not_found'; end if;
  update posts set caption = left(coalesce(btrim(p_caption), ''), 2000), photos = (
    select jsonb_agg(case when coalesce(btrim(p_caps[t.i::int]), '') = '' then t.ph - 'cap'
                          else jsonb_set(t.ph, '{cap}', to_jsonb(left(btrim(p_caps[t.i::int]), 300))) end order by t.i)
    from jsonb_array_elements(r.photos) with ordinality as t(ph, i))
  where id = p_post;
  return jsonb_build_object('ok', true);
end $$;
revoke all on function public.set_post_captions(uuid, text, text[]) from public, anon;
grant execute on function public.set_post_captions(uuid, text, text[]) to authenticated;
