-- Situación de cada chofer: Activo, Trabajando en otro proyecto, Sin permiso de ingreso, Desvinculado o Inactivo
-- (con nota y desde cuándo). Mismo patrón que 16-estado-placas.sql.
-- Requiere haber ejecutado antes 16-estado-placas.sql. Se puede ejecutar más de una vez.
-- - Asignables a viajes (habilitada = true): Activo y Trabajando en otro proyecto (la nota dice en cuál).
-- - No asignables (habilitada = false): Sin permiso de ingreso, Desvinculado e Inactivo.
--   "Inactivo" es lo que antes era un chofer deshabilitado sin más detalle.
-- - Cada cambio queda en el historial choferes_situacion_hist.
-- - Es solo aditivo: agrega columnas con valor por defecto; no cambia ni borra datos existentes.

alter table choferes add column if not exists situacion text not null default 'Activo';
alter table choferes add column if not exists situacion_nota text not null default '';
alter table choferes add column if not exists situacion_desde timestamptz;
do $$ begin
  alter table choferes add constraint choferes_situacion_ok
    check (situacion in ('Activo', 'Trabajando en otro proyecto', 'Sin permiso de ingreso', 'Desvinculado', 'Inactivo'));
exception when duplicate_object then null; end $$;

create table if not exists choferes_situacion_hist (
  id         text primary key default nuevo_id(),
  chofer_id  text not null,
  chofer     text not null,
  situacion  text not null,
  nota       text not null default '',
  desde      timestamptz not null default now(),
  por        text not null default ''
);
alter table choferes_situacion_hist enable row level security;
revoke all on choferes_situacion_hist from anon, authenticated;

-- Mantiene situación y habilitada de acuerdo.
create or replace function choferes_situacion_sync() returns trigger language plpgsql as $$
begin
  new.situacion := coalesce(new.situacion, 'Activo'); new.situacion_nota := coalesce(new.situacion_nota, '');
  new.habilitada := coalesce(new.habilitada, true);
  if tg_op = 'INSERT' then
    if new.situacion = 'Activo' and not new.habilitada then new.situacion := 'Inactivo'; end if;
    new.habilitada := new.situacion in ('Activo', 'Trabajando en otro proyecto');
    new.situacion_desde := coalesce(new.situacion_desde, now());
  else
    if new.situacion is distinct from old.situacion then
      new.habilitada := new.situacion in ('Activo', 'Trabajando en otro proyecto');
    elsif new.habilitada is distinct from old.habilitada then
      new.situacion := case when new.habilitada then 'Activo' else 'Inactivo' end;
    end if;
    if new.situacion is distinct from old.situacion then
      new.situacion_desde := now();
      if new.situacion = 'Activo' then new.situacion_nota := ''; end if;
    end if;
  end if;
  if tg_op = 'INSERT' or new.situacion is distinct from old.situacion or new.situacion_nota is distinct from old.situacion_nota then
    insert into choferes_situacion_hist (chofer_id, chofer, situacion, nota, por)
    values (new.id, trim(new.nombre), new.situacion, new.situacion_nota, coalesce(nullif(current_setting('app.actor', true), ''), ''));
  end if;
  return new;
end $$;
create or replace trigger choferes_situacion_sync before insert or update on choferes for each row execute function choferes_situacion_sync();

-- Situación inicial: los habilitados quedan Activos y los deshabilitados Inactivos (nadie queda como Desvinculado por error).
update choferes set situacion = case when habilitada then 'Activo' else 'Inactivo' end,
                    situacion_desde = coalesce(situacion_desde, now())
 where situacion_desde is null;

-- El administrador recibe la situación de cada chofer (se agrega a lo que ya entrega f_admin_state)
do $$
declare d text := pg_get_functiondef('public.f_admin_state(int)'::regprocedure);
        m text := $m$'habilitada', habilitada, 'pin', pin)$m$;
begin
  if d like '%situacion_nota%' then return; end if;
  if (length(d) - length(replace(d, m, ''))) <> length(m) then raise exception 'marcador no único en f_admin_state'; end if;
  d := replace(d, m, $m$'habilitada', habilitada, 'pin', pin, 'situacion', situacion, 'situacion_nota', situacion_nota, 'situacion_desde', ms(situacion_desde))$m$);
  execute d;
end $$;

-- Cambiar la situación de uno o varios choferes. ids: lista de id. Lo usa el administrador en Recursos › Choferes.
create or replace function f_chofer_situacion(ids jsonb, p_sit text, p_nota text) returns jsonb language plpgsql as $$
declare n int;
begin
  if jsonb_typeof(ids) <> 'array' or jsonb_array_length(ids) = 0 then perform e('No elegiste choferes.'); end if;
  if coalesce(p_sit, '') not in ('Activo', 'Trabajando en otro proyecto', 'Sin permiso de ingreso', 'Desvinculado', 'Inactivo') then
    perform e('Elige la situación: Activo, Trabajando en otro proyecto, Sin permiso de ingreso, Desvinculado o Inactivo.');
  end if;
  update choferes set situacion = p_sit, situacion_nota = case when p_sit = 'Activo' then '' else left(trim(coalesce(p_nota, '')), 200) end
   where id in (select jsonb_array_elements_text(ids));
  get diagnostics n = row_count;
  perform audit('chofer_situacion', n || ' chofer(es) → ' || p_sit || coalesce(' · ' || nullif(trim(p_nota), ''), ''));
  return to_jsonb(n);
end $$;
revoke all on function f_chofer_situacion(jsonb, text, text) from public, anon, authenticated;

do $$
declare d text := pg_get_functiondef('public.api_core(text,jsonb)'::regprocedure); m1 text := E'  when ''api_saveItem'' then';
begin
  if d like '%api_choferSituacion%' then return; end if;
  if (length(d) - length(replace(d, m1, ''))) <> length(m1) then raise exception 'marcador no único en api_core'; end if;
  d := replace(d, m1, E'  when ''api_choferSituacion'' then perform auth(a ->> 0); return f_chofer_situacion(coalesce(a -> 1, ''[]''), a ->> 2, a ->> 3);\n' || m1);
  execute d;
end $$;

-- Revisión: choferes por proyecto y situación
select proyecto, situacion, count(*) from choferes group by 1, 2 order by 1, 2;
