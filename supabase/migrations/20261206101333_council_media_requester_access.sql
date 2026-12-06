-- Council members receive a private media requester profile; the media manager remains the only administrator.
insert into public.md_staff (full_name, title, category, manager_role, active, sort)
select left(btrim(m.full_name),120), 'عضو المجلس التنفيذي', 'upper', m.role, true,
       9000 + row_number() over (order by m.role)::int
from public.managers m
where m.role in ('gm','fin','it','kg','mt','adm','ped','qa','hr','par')
  and not exists (
    select 1 from public.md_staff s
    where s.manager_role = m.role
       or (lower(btrim(s.full_name)) = lower(btrim(m.full_name)) and s.category = 'upper')
  );

insert into public.md_manager_requesters (manager_user_id, staff_id)
select m.user_id, s.id
from public.managers m
join public.md_staff s on s.manager_role = m.role and s.active
where m.role in ('gm','fin','it','kg','mt','adm','ped','qa','hr','par')
on conflict (manager_user_id) do update
set staff_id = excluded.staff_id
where public.md_manager_requesters.staff_id is distinct from excluded.staff_id;

create or replace function public.md_manager_requester_profile()
returns jsonb language plpgsql stable security definer
set search_path to 'public','extensions'
as $function$
declare v_staff public.md_staff%rowtype;
begin
  if auth.uid() is null or not exists (
    select 1 from public.managers m where m.user_id=auth.uid()
      and m.role in ('gm','fin','it','kg','mt','adm','ped','qa','hr','par')
  ) then raise exception 'هذه الخدمة مخصصة لأعضاء المجلس التنفيذي.'; end if;
  select s.* into v_staff
  from public.md_manager_requesters mr
  join public.managers m on m.user_id=mr.manager_user_id
  join public.md_staff s on s.id=mr.staff_id and s.active
  where mr.manager_user_id=auth.uid()
    and m.role in ('gm','fin','it','kg','mt','adm','ped','qa','hr','par');
  if not found then raise exception 'لم يتم إعداد ملف طلبات الإعلام لهذا الحساب.'; end if;
  return jsonb_build_object('staff_id',v_staff.id,'full_name',v_staff.full_name,'title',v_staff.title);
end;
$function$;

create or replace function public.md_manager_requester_my_requests()
returns setof jsonb language plpgsql stable security definer
set search_path to 'public','extensions'
as $function$
declare v_staff_id uuid;
begin
  if auth.uid() is null or not exists (
    select 1 from public.managers m where m.user_id=auth.uid()
      and m.role in ('gm','fin','it','kg','mt','adm','ped','qa','hr','par')
  ) then raise exception 'غير مخوّل للوصول إلى طلبات الإعلام.'; end if;
  select mr.staff_id into v_staff_id from public.md_manager_requesters mr
  where mr.manager_user_id=auth.uid();
  if v_staff_id is null then raise exception 'لم يتم إعداد ملف طلبات الإعلام لهذا الحساب.'; end if;
  return query
    select (to_jsonb(r) - 'manager_notes' - 'assignment' - 'deliverables' - 'reviews' - 'comments' - 'participation' - 'pub_draft' - 'instructions')
      || jsonb_build_object('notes',coalesce((
        select jsonb_agg(jsonb_build_object('by_name',n.by_name,'at',n.created_at,'text',n.text) order by n.created_at)
        from public.md_notes n where n.request_id=r.id and not n.to_mgr
      ),'[]'::jsonb))
    from public.md_requests r where r.requester_id=v_staff_id
    order by r.created_at desc limit 200;
end;
$function$;

create or replace function public.md_manager_requester_submit(
  p_type text,p_title text,p_details jsonb default '{}'::jsonb,p_needed date default null::date
)
returns jsonb language plpgsql security definer
set search_path to 'public','extensions'
as $function$
declare
  v_staff public.md_staff%rowtype;
  v_num text;
  v_id uuid;
  v_status text := 'submitted';
  v_year int := extract(year from now())::int;
  v_counter int;
begin
  if auth.uid() is null or not exists (
    select 1 from public.managers m where m.user_id=auth.uid()
      and m.role in ('gm','fin','it','kg','mt','adm','ped','qa','hr','par')
  ) then raise exception 'غير مخوّل لتقديم طلبات الإعلام.'; end if;
  select s.* into v_staff from public.md_manager_requesters mr
  join public.md_staff s on s.id=mr.staff_id and s.active
  where mr.manager_user_id=auth.uid();
  if not found then raise exception 'لم يتم إعداد ملف طلبات الإعلام لهذا الحساب.'; end if;
  if p_type not in ('coverage','design','print') then raise exception 'نوع الطلب غير صالح'; end if;
  if char_length(trim(coalesce(p_title,'')))<3 then raise exception 'عنوان الطلب قصير'; end if;
  if char_length(trim(p_title))>200 then raise exception 'عنوان الطلب طويل'; end if;
  if (select count(*) from public.md_requests where requester_id=v_staff.id and created_at>now()-interval '1 hour')>=10 then
    raise exception 'تجاوزتَ الحد المسموح من الطلبات في الساعة، حاول لاحقًا';
  end if;
  if p_type='coverage' and coalesce(p_details->>'date','')<>'' and coalesce(p_details->>'from','')<>'' and coalesce(p_details->>'to','')<>'' then
    if public.md_slot_conflict(p_details->>'date',p_details->>'from',p_details->>'to',null) is not null then
      raise exception 'الفترة المختارة محجوزة لتغطية أخرى، اختر توقيتًا آخر.';
    end if;
  end if;
  insert into public.md_counters(year,last) values(v_year,1)
  on conflict(year) do update set last=public.md_counters.last+1 returning last into v_counter;
  v_num:='TAW-'||v_year||'-'||lpad(v_counter::text,4,'0');
  -- NULL reviewer_role leaves route selection to the media manager.
  insert into public.md_requests(number,type,requester_id,reviewer_role,status,title,details,needed_by)
  values(v_num,p_type,v_staff.id,null,v_status,trim(p_title),coalesce(p_details,'{}'::jsonb),p_needed)
  returning id into v_id;
  insert into public.md_events(request_id,actor,action,to_value)
  values(v_id,v_staff.full_name,'تقديم الطلب',v_status);
  begin
    perform public.cn_notify(array['md'],E'📥 طلب جديد '||v_num||E'\\nمن: '||v_staff.full_name||E'\\n'||trim(p_title));
  exception when others then null;
  end;
  return jsonb_build_object('id',v_id,'number',v_num,'status',v_status);
end;
$function$;

revoke execute on function public.md_manager_requester_profile() from public,anon;
revoke execute on function public.md_manager_requester_my_requests() from public,anon;
revoke execute on function public.md_manager_requester_submit(text,text,jsonb,date) from public,anon;
grant execute on function public.md_manager_requester_profile() to authenticated;
grant execute on function public.md_manager_requester_my_requests() to authenticated;
grant execute on function public.md_manager_requester_submit(text,text,jsonb,date) to authenticated;
