-- صباح: أذون التحويل بين الفروع (من الفرع الرئيسي للفروع التانية) + تأكيد الاستلام
-- المشتريات والجرد والمصروفات بتتحفظ في month_data زي ما هي، وقائمة الأصناف في branch_items بتاع الفرع الرئيسي.

create table if not exists public.transfers (
  id uuid primary key default gen_random_uuid(),
  from_branch uuid not null references public.branches(id) on delete cascade,
  to_branch uuid not null references public.branches(id) on delete cascade,
  d date not null,
  lines jsonb not null default '[]'::jsonb,
  status text not null default 'sent' check (status in ('sent','received')),
  created_by uuid default auth.uid(),
  created_email text,
  created_at timestamptz not null default now(),
  received_by uuid,
  received_email text,
  received_at timestamptz,
  constraint transfers_diff_branch check (from_branch <> to_branch)
);
create index if not exists transfers_from_idx on public.transfers(from_branch, d);
create index if not exists transfers_to_idx on public.transfers(to_branch, d);

alter table public.transfers enable row level security;

-- أي إذن جديد بيبدأ "مُرسَل" وباسم اللي عمله، مهما اتبعت من المتصفح
create or replace function public.transfer_stamp()
 returns trigger language plpgsql security definer set search_path to 'public'
as $$
begin
  new.status := 'sent';
  new.created_by := auth.uid();
  new.created_email := (select email from public.profiles where id = auth.uid());
  new.received_by := null; new.received_email := null; new.received_at := null;
  return new;
end $$;
drop trigger if exists transfer_stamp_trg on public.transfers;
create trigger transfer_stamp_trg before insert on public.transfers for each row execute function public.transfer_stamp();

drop policy if exists transfers_select on public.transfers;
create policy transfers_select on public.transfers for select to authenticated
  using (public.can_read(from_branch) or public.can_read(to_branch));
drop policy if exists transfers_insert on public.transfers;
create policy transfers_insert on public.transfers for insert to authenticated
  with check (public.can_write(from_branch));
drop policy if exists transfers_delete on public.transfers;
create policy transfers_delete on public.transfers for delete to authenticated
  using (public.can_write(from_branch) and status = 'sent');
-- مفيش update مباشر: الاستلام بس من خلال receive_transfer

-- تأكيد الاستلام: مسموح لمستخدم الفرع المستلم (أو الأدمن) بس، ومرة واحدة
create or replace function public.receive_transfer(p_id uuid)
 returns public.transfers language plpgsql security definer set search_path to 'public'
as $$
declare t public.transfers;
begin
  select * into t from public.transfers where id = p_id for update;
  if not found then raise exception 'إذن التحويل مش موجود'; end if;
  if not public.can_write(t.to_branch) then raise exception 'مش مسموح لك تأكد استلام التحويل ده'; end if;
  if t.status = 'received' then raise exception 'التحويل ده اتستلم قبل كده'; end if;
  update public.transfers
     set status = 'received', received_by = auth.uid(), received_at = now(),
         received_email = (select email from public.profiles where id = auth.uid())
   where id = p_id returning * into t;
  insert into public.audit_log (user_id, email, branch_id, action, target, detail)
  values (auth.uid(), t.received_email, t.to_branch, 'transfer_receive', t.d::text, jsonb_build_object('id', t.id, 'lines', jsonb_array_length(t.lines)));
  return t;
end $$;

grant select, insert, delete on public.transfers to authenticated;
grant all on public.transfers to service_role;
grant execute on function public.receive_transfer(uuid) to authenticated;
revoke execute on function public.receive_transfer(uuid) from anon;

-- كل المستخدمين يشوفوا أسامي الفروع بس (مش بياناتها)، علشان التحويلات تعرف الفرع الرئيسي والفرع المستلم.
-- بيانات الشهور والأصناف لسه محكومة بـ can_read لكل فرع.
drop policy if exists branches_select on public.branches;
create policy branches_select on public.branches for select to authenticated
  using (public.my_role() is not null);
