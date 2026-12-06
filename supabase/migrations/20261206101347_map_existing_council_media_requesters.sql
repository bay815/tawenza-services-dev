-- Reuse existing upper-management staff rows where present; mark them as council system identities.
update public.md_staff s
set manager_role=m.role,
    title=coalesce(nullif(btrim(s.title),''),'عضو المجلس التنفيذي'),
    active=true
from public.managers m
where m.role in ('gm','fin','it','kg','mt','adm','ped','qa','hr','par')
  and lower(btrim(s.full_name))=lower(btrim(m.full_name))
  and s.category='upper'
  and s.manager_role is null
  and not exists (select 1 from public.md_staff sx where sx.manager_role=m.role);

insert into public.md_manager_requesters(manager_user_id,staff_id)
select m.user_id,s.id
from public.managers m
join public.md_staff s on s.manager_role=m.role and s.active
where m.role in ('gm','fin','it','kg','mt','adm','ped','qa','hr','par')
on conflict(manager_user_id) do update
set staff_id=excluded.staff_id
where public.md_manager_requesters.staff_id is distinct from excluded.staff_id;
