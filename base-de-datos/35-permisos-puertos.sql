-- 35 · Permisos de los choferes en los distintos puertos / terminales. Requiere haber ejecutado antes 33 y 34.
-- Un chofer puede tener un "Permiso de puerto" por cada puerto (TPG, NAPORTEC, CONTECOM, DP WORLD…), cada uno con su número,
-- vencimiento, enlace y PDF. Entra al semáforo y a la campana igual que los demás documentos (se muestra "Permiso de puerto · TPG").
-- - Lista de puertos editable por el administrador (api_documentoPuertoNuevo / api_documentoPuertoBorrar). Un puerto con permisos
--   registrados no se puede quitar hasta quitar esos permisos.
-- - El tipo de chofer "Carnet de acceso al puerto" pasa a llamarse "Permiso de puerto" (los ya cargados se renombran; el puerto queda vacío
--   y se completa al editarlos).
-- Idempotente. Deshacer: 35-permisos-puertos-rollback.sql.

create table if not exists documentos_puertos (
  nombre text primary key,
  orden  serial
);
create unique index if not exists documentos_puertos_uno on documentos_puertos (lower(nombre));
alter table documentos_puertos enable row level security;
revoke all on documentos_puertos from anon, authenticated;
insert into documentos_puertos (nombre) values ('TPG'), ('NAPORTEC'), ('CONTECOM'), ('DP WORLD') on conflict do nothing;

alter table documentos add column if not exists puerto text not null default '';
drop index if exists documentos_uno;
create unique index if not exists documentos_uno on documentos (ent, ent_id, lower(tipo), lower(puerto));
update documentos set tipo = 'Permiso de puerto' where ent = 'chofer' and tipo = 'Carnet de acceso al puerto';

create or replace function f_documentos_tipos(p_ent text) returns text[] language sql immutable as $$
  select case p_ent
    when 'placa'  then array['Matrícula','SOAT','Revisión técnica vehicular','Póliza de seguro','Permiso de operación','Seguro de carga','Otro']
    when 'chofer' then array['Licencia de conducir','Certificado médico','Permiso de puerto','Certificado de antecedentes','Curso de capacitación','Otro']
    else array[]::text[] end
$$;

create or replace function f_documentos_listar() returns jsonb language sql stable as $$
  select jsonb_build_object(
    'hoy', to_char((now() at time zone 'America/Guayaquil')::date, 'YYYY-MM-DD'),
    'tipos', jsonb_build_object('placa', to_jsonb(f_documentos_tipos('placa')), 'chofer', to_jsonb(f_documentos_tipos('chofer'))),
    'puertos', coalesce((select jsonb_agg(nombre order by orden) from documentos_puertos), '[]'::jsonb),
    'docs', coalesce((
      select jsonb_agg(jsonb_build_object(
          'id', d.id, 'ent', d.ent, 'ent_id', d.ent_id, 'nombre', x.nombre, 'proyecto', x.proyecto, 'activo', x.activo,
          'tipo', d.tipo, 'puerto', d.puerto, 'numero', d.numero, 'emision', to_char(d.emision, 'YYYY-MM-DD'), 'vence', to_char(d.vence, 'YYYY-MM-DD'),
          'enlace', d.enlace, 'nota', d.nota,
          'archivo', a.doc_id is not null, 'archivo_tam', a.tam, 'archivo_nombre', a.nombre) order by d.vence, x.nombre)
      from documentos d
      join (select 'placa' as ent, id, trim(placa) as nombre, proyecto, habilitada as activo from placas
            union all
            select 'chofer', id, trim(nombre), proyecto, habilitada from choferes) x on x.ent = d.ent and x.id = d.ent_id
      left join (select doc_id, tam, nombre from documentos_archivos) a on a.doc_id = d.id), '[]'::jsonb),
    'placas', coalesce((select jsonb_agg(jsonb_build_object('id', id, 'nombre', trim(placa), 'proyecto', proyecto, 'activo', habilitada) order by trim(placa)) from placas), '[]'::jsonb),
    'choferes', coalesce((select jsonb_agg(jsonb_build_object('id', id, 'nombre', trim(nombre), 'proyecto', proyecto, 'activo', habilitada) order by trim(nombre)) from choferes), '[]'::jsonb))
$$;

create or replace function f_documento_guardar(a jsonb) returns jsonb language plpgsql as $$
declare
  id_ text := nullif(a ->> 'id', ''); ent_ text := coalesce(a ->> 'ent', ''); eid text := coalesce(a ->> 'ent_id', '');
  tipo_ text := btrim(coalesce(a ->> 'tipo', '')); num text := btrim(coalesce(a ->> 'numero', ''));
  enl text := btrim(coalesce(a ->> 'enlace', '')); nota_ text := btrim(coalesce(a ->> 'nota', ''));
  pto text := btrim(coalesce(a ->> 'puerto', ''));
  em date; ve date; nom text; viejo documentos; etq text;
begin
  if ent_ not in ('placa', 'chofer') then perform e('Elige si el documento es de una placa o de un chofer.'); end if;
  if ent_ = 'placa' then select trim(placa) into nom from placas where id = eid;
  else select trim(nombre) into nom from choferes where id = eid; end if;
  if nom is null then perform e('Elige la ' || case ent_ when 'placa' then 'placa' else 'persona' end || ' del documento.'); end if;
  if not (tipo_ = any (f_documentos_tipos(ent_))) then perform e('Elige un tipo de documento de la lista.'); end if;
  if ent_ = 'chofer' and tipo_ = 'Permiso de puerto' then
    select nombre into pto from documentos_puertos where lower(nombre) = lower(pto);
    if pto is null then perform e('Elige el puerto del permiso.'); end if;
  else
    pto := '';
  end if;
  begin ve := nullif(a ->> 'vence', '')::date; exception when others then ve := null; end;
  begin em := nullif(a ->> 'emision', '')::date; exception when others then perform e('La fecha de emisión no es válida.'); end;
  if ve is null then perform e('Escribe la fecha de vencimiento.'); end if;
  if ve < date '2000-01-01' or ve > date '2100-12-31' then perform e('La fecha de vencimiento no parece correcta.'); end if;
  if em is not null and em > ve then perform e('La emisión no puede ser posterior al vencimiento.'); end if;
  if length(num) > 60 then perform e('El número es muy largo (máximo 60).'); end if;
  if length(nota_) > 300 then perform e('La nota es muy larga (máximo 300).'); end if;
  if enl <> '' and (enl !~* '^https?://[^\s<>"'']+$' or length(enl) > 500) then perform e('El enlace al archivo debe empezar con https:// (por ejemplo, un enlace de Google Drive).'); end if;
  if id_ is not null then
    select * into viejo from documentos where id = id_;
    if viejo.id is null then perform e('El documento ya no existe. Actualiza la pantalla.'); end if;
  end if;
  etq := tipo_ || case when pto <> '' then ' ' || pto else '' end;
  if exists (select 1 from documentos where ent = ent_ and ent_id = eid and lower(tipo) = lower(tipo_) and lower(puerto) = lower(pto) and id is distinct from id_) then
    perform e(nom || ' ya tiene registrado «' || etq || '». Edítalo para renovarlo.');
  end if;
  if id_ is null then
    insert into documentos (ent, ent_id, tipo, puerto, numero, emision, vence, enlace, nota, por) values (ent_, eid, tipo_, pto, num, em, ve, enl, nota_, actor());
    perform audit('documentos', 'nuevo · ' || nom || ' · ' || etq || ' · vence ' || to_char(ve, 'DD/MM/YYYY'));
  else
    update documentos set ent = ent_, ent_id = eid, tipo = tipo_, puerto = pto, numero = num, emision = em, vence = ve, enlace = enl, nota = nota_, por = actor() where id = id_;
    perform audit('documentos', 'editado · ' || nom || ' · ' || etq || ' · vence ' || to_char(ve, 'DD/MM/YYYY'));
  end if;
  return f_documentos_listar();
end $$;
revoke all on function f_documento_guardar(jsonb) from public, anon, authenticated;

create or replace function f_documento_puerto_nuevo(p_nombre text) returns jsonb language plpgsql as $$
declare n text := regexp_replace(btrim(coalesce(p_nombre, '')), '\s+', ' ', 'g');
begin
  if length(n) < 2 or length(n) > 30 then perform e('Escribe el nombre del puerto o terminal (2 a 30 letras).'); end if;
  if exists (select 1 from documentos_puertos where lower(nombre) = lower(n)) then perform e('Ese puerto ya está en la lista.'); end if;
  insert into documentos_puertos (nombre) values (n);
  perform audit('documentos', 'puerto agregado · ' || n);
  return f_documentos_listar();
end $$;

create or replace function f_documento_puerto_borrar(p_nombre text) returns jsonb language plpgsql as $$
declare n int;
begin
  select count(*) into n from documentos where lower(puerto) = lower(coalesce(p_nombre, ''));
  if n > 0 then perform e('«' || p_nombre || '» tiene ' || n || ' permiso' || case when n = 1 then '' else 's' end || ' registrado' || case when n = 1 then '' else 's' end || '. Quítalos antes de quitar el puerto.'); end if;
  delete from documentos_puertos where lower(nombre) = lower(coalesce(p_nombre, ''));
  perform audit('documentos', 'puerto quitado · ' || coalesce(p_nombre, ''));
  return f_documentos_listar();
end $$;
revoke all on function f_documento_puerto_nuevo(text) from public, anon, authenticated;
revoke all on function f_documento_puerto_borrar(text) from public, anon, authenticated;

do $$
declare d text := pg_get_functiondef('public.api_core(text,jsonb)'::regprocedure); m text := E'  when ''api_logError'' then';
begin
  if d like '%api_documentoPuertoNuevo%' then return; end if;
  if (length(d) - length(replace(d, m, ''))) <> length(m) then raise exception 'marcador no único'; end if;
  d := replace(d, m, E'  when ''api_documentoPuertoNuevo'' then perform auth(a ->> 0); return f_documento_puerto_nuevo(a ->> 1);\n'
    || E'  when ''api_documentoPuertoBorrar'' then perform auth(a ->> 0); return f_documento_puerto_borrar(a ->> 1);\n' || m);
  execute d;
end $$;
