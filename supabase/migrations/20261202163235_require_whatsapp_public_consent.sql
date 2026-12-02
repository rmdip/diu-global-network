-- Require explicit consent before a WhatsApp number is stored for public display.
alter table public.pins
  add column if not exists whatsapp_public boolean not null default false;

do $$
begin
  if not exists (
    select 1 from pg_constraint
    where conrelid = 'public.pins'::regclass
      and conname = 'pins_whatsapp_consent_check'
  ) then
    alter table public.pins
      add constraint pins_whatsapp_consent_check
      check (whatsapp = '' or whatsapp_public = true);
  end if;
end
$$;

drop function if exists public.upsert_pin(text,text,text,text,text,text,integer,text,text,text,text);

create function public.upsert_pin(
  p_token text,
  p_student_id text,
  p_name text,
  p_country text,
  p_city text,
  p_dept text,
  p_year integer,
  p_role text,
  p_what text,
  p_link text,
  p_whatsapp text,
  p_whatsapp_public boolean
)
returns uuid
language plpgsql
security definer
set search_path to 'public', 'extensions'
as $function$
declare
  v_id uuid;
  v_hash text;
  v_student_id text;
  v_whatsapp text;
  v_whatsapp_public boolean;
begin
  if p_token is null or char_length(p_token) < 32 then
    raise exception 'invalid token';
  end if;

  v_student_id := coalesce(nullif(trim(p_student_id), ''), '');
  if v_student_id <> '' and v_student_id !~ '^[0-9]{2,3}-[0-9]{2,3}-[0-9]{2,6}$' then
    raise exception 'invalid student id' using errcode = '22023';
  end if;

  v_whatsapp := regexp_replace(coalesce(trim(p_whatsapp), ''), '[^0-9]', '', 'g');
  v_whatsapp_public := coalesce(p_whatsapp_public, false);

  if v_whatsapp <> '' and v_whatsapp !~ '^[1-9][0-9]{7,14}$' then
    raise exception 'invalid WhatsApp number; include country code' using errcode = '22023';
  end if;
  if v_whatsapp <> '' and not v_whatsapp_public then
    raise exception 'WhatsApp requires explicit public sharing consent' using errcode = '22023';
  end if;
  if v_whatsapp = '' then
    v_whatsapp_public := false;
  end if;

  v_hash := encode(extensions.digest(p_token, 'sha256'), 'hex');

  if not exists (select 1 from public.pins where token_hash = v_hash)
     and (select count(*) from public.pins where status = 'pending') >= 500 then
    raise exception 'review queue is full' using errcode = '53400';
  end if;

  insert into public.pins
    (token_hash, student_id, name, country, city, dept, year, role, what, link, whatsapp, whatsapp_public, status)
  values
    (v_hash, v_student_id, trim(p_name), p_country, coalesce(trim(p_city), ''),
     p_dept, p_year, coalesce(p_role, 'alumni'), coalesce(trim(p_what), ''),
     coalesce(trim(p_link), ''), v_whatsapp, v_whatsapp_public, 'pending')
  on conflict (token_hash) do update set
    student_id = excluded.student_id,
    name = excluded.name,
    country = excluded.country,
    city = excluded.city,
    dept = excluded.dept,
    year = excluded.year,
    role = excluded.role,
    what = excluded.what,
    link = excluded.link,
    whatsapp = excluded.whatsapp,
    whatsapp_public = excluded.whatsapp_public,
    status = 'pending',
    updated_at = now()
  returning id into v_id;

  return v_id;
end
$function$;

create or replace function public.my_pin(p_token text)
returns json
language sql
stable
security definer
set search_path to 'public', 'extensions'
as $function$
  select json_build_object(
    'id', id,
    'status', status,
    'student_id', student_id,
    'name', name,
    'country', country,
    'city', city,
    'dept', dept,
    'year', year,
    'role', role,
    'what', what,
    'link', link,
    'whatsapp', whatsapp,
    'whatsapp_public', whatsapp_public
  )
  from public.pins
  where token_hash = encode(extensions.digest(p_token, 'sha256'), 'hex')
$function$;

notify pgrst, 'reload schema';
