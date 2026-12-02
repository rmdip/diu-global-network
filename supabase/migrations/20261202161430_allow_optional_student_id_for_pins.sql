-- Keep Student ID optional for the public pin form.
-- The front end may send an empty string when no Student ID is supplied.
create or replace function public.upsert_pin(
  p_token text,
  p_student_id text,
  p_name text,
  p_country text,
  p_city text,
  p_dept text,
  p_year integer,
  p_role text,
  p_what text,
  p_link text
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
begin
  if p_token is null or char_length(p_token) < 32 then
    raise exception 'invalid token';
  end if;

  v_student_id := coalesce(nullif(trim(p_student_id), ''), '');
  if v_student_id <> '' and v_student_id !~ '^[0-9]{2,3}-[0-9]{2,3}-[0-9]{2,6}$' then
    raise exception 'invalid student id' using errcode = '22023';
  end if;

  v_hash := encode(extensions.digest(p_token, 'sha256'), 'hex');

  if not exists (select 1 from public.pins where token_hash = v_hash)
     and (select count(*) from public.pins where status = 'pending') >= 500 then
    raise exception 'review queue is full' using errcode = '53400';
  end if;

  insert into public.pins
    (token_hash, student_id, name, country, city, dept, year, role, what, link, status)
  values
    (v_hash, v_student_id, trim(p_name), p_country, coalesce(trim(p_city), ''),
     p_dept, p_year, coalesce(p_role, 'alumni'), coalesce(trim(p_what), ''),
     coalesce(trim(p_link), ''), 'pending')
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
    status = 'pending',
    updated_at = now()
  returning id into v_id;

  return v_id;
end
$function$;
