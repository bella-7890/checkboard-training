-- 교육 준비 체크 보드: Supabase 설정 SQL
-- 사용법: Supabase 대시보드 > SQL Editor 에 이 파일 전체를 붙여 넣고 Run 을 누른다.
-- 주의: 0번에서 public 스키마의 모든 표와 함수를 지우고 처음부터 다시 만든다.
--       그래서 실행하면 저장돼 있던 자료가 모두 사라진다. 연습용 프로젝트에서만 실행한다.
--       DB 구조를 고칠 때도 이 파일을 고쳐 전체를 다시 실행하는 것으로 끝낸다.

-- 0. public 스키마 비우기 ------------------------------------------------

do $$
declare r record;
begin
  for r in (select tablename from pg_tables where schemaname = 'public') loop
    execute format('drop table if exists public.%I cascade', r.tablename);
  end loop;
  for r in (
    select p.oid::regprocedure as sig
    from pg_proc p
    join pg_namespace n on n.oid = p.pronamespace
    where n.nspname = 'public'
      and not exists (select 1 from pg_depend d where d.objid = p.oid and d.deptype = 'e')  -- 확장 기능의 함수는 남긴다
  ) loop
    execute format('drop function if exists %s cascade', r.sig);
  end loop;
end $$;

-- 1. 표 ---------------------------------------------------------------

create table if not exists public.trainings (
  id            uuid primary key default gen_random_uuid(),
  name          text not null
                check (char_length(name) between 1 and 50 and name = btrim(name)),
  training_date date not null,
  registered_by text not null
                check (char_length(registered_by) between 1 and 20 and registered_by = btrim(registered_by)),
  created_at    timestamptz not null default now()
);

create table if not exists public.training_items (
  id          uuid primary key default gen_random_uuid(),
  training_id uuid not null references public.trainings (id) on delete cascade,
  seq         int  not null check (seq between 1 and 6),
  name        text not null,
  due_date    date not null,
  is_done     boolean not null default false,
  unique (training_id, seq)
);

create index if not exists training_items_training_id_idx
  on public.training_items (training_id);

-- 2. 권한 (로그인이 없으므로 공개 키가 할 수 있는 일을 좁게 정한다) --------

alter table public.trainings      enable row level security;
alter table public.training_items enable row level security;

-- 일단 모두 거둔 뒤, 필요한 것만 다시 허용한다.
revoke all on public.trainings      from anon, authenticated;
revoke all on public.training_items from anon, authenticated;

-- 읽기: 교육과 항목 모두
grant select on public.trainings      to anon;
grant select on public.training_items to anon;

drop policy if exists "trainings_read" on public.trainings;
create policy "trainings_read" on public.trainings
  for select to anon using (true);

drop policy if exists "items_read" on public.training_items;
create policy "items_read" on public.training_items
  for select to anon using (true);

-- 수정: 항목의 is_done 열 하나만
grant update (is_done) on public.training_items to anon;

drop policy if exists "items_update_done" on public.training_items;
create policy "items_update_done" on public.training_items
  for update to anon using (true) with check (true);

-- 삭제: 교육 한 건. 그 교육의 항목은 연결되어 함께 지워진다.
grant delete on public.trainings to anon;

drop policy if exists "trainings_delete" on public.trainings;
create policy "trainings_delete" on public.trainings
  for delete to anon using (true);

-- 직접 추가와 항목만 따로 삭제하는 것은 허용하지 않는다. (정책도 권한도 주지 않음)

-- 3. 교육 등록 함수 ----------------------------------------------------
-- 교육 1건과 준비 항목 6건을 한 번에 저장한다. 중간에 실패하면 전부 취소된다.
-- 준비 항목 여섯 개와 "교육일 며칠 전"은 이 함수 안에만 적는다.

create or replace function public.create_training(p_name text, p_date date, p_registrant text)
returns uuid
language plpgsql
security definer
set search_path = public
as $$
declare
  v_name text := btrim(coalesce(p_name, ''));
  v_reg  text := btrim(coalesce(p_registrant, ''));
  v_id   uuid;
begin
  if v_name = '' then
    raise exception '교육 이름을 입력해 주세요.';
  end if;
  if char_length(v_name) > 50 then
    raise exception '교육 이름은 50자까지 입력할 수 있습니다.';
  end if;
  if p_date is null then
    raise exception '교육일을 선택해 주세요.';
  end if;
  if v_reg = '' then
    raise exception '등록자를 입력해 주세요.';
  end if;
  if char_length(v_reg) > 20 then
    raise exception '등록자 이름은 20자까지 입력할 수 있습니다.';
  end if;

  insert into public.trainings (name, training_date, registered_by)
  values (v_name, p_date, v_reg)
  returning id into v_id;

  insert into public.training_items (training_id, seq, name, due_date)
  select v_id, r.seq, r.name, p_date - r.days_before
  from (values
    (1, '강의장 예약',   14),
    (2, '강사 일정 확정', 14),
    (3, '수강 안내 발송',  7),
    (4, '교재 인쇄',       5),
    (5, '다과 주문',       3),
    (6, '장비 점검',       1)
  ) as r(seq, name, days_before);

  return v_id;
end;
$$;

revoke all on function public.create_training(text, date, text) from public;
grant execute on function public.create_training(text, date, text) to anon;

-- 4. 새 구조를 바로 쓰게 하기 ---------------------------------------------
notify pgrst, 'reload schema';
