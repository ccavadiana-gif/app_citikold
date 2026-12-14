-- 33 · Documentos y vencimientos de placas y choferes (Etapa 1 del TMS).
-- Tabla nueva "documentos": un registro por placa o chofer y tipo de documento, con número, fecha de emisión,
-- fecha de vencimiento, enlace opcional al archivo (Drive u otro) y nota. No toca viajes ni jornadas.
-- - api_documentos: ver la lista (administrador y despacho, solo lectura para despacho).
-- - api_documentoGuardar / api_documentoBorrar: crear, editar (renovar) y quitar; solo administrador.
-- La app calcula el semáforo (vencido, por vencer en 30 días, vigente) y avisa en la campana.
-- Tipos para Ecuador: placa = Matrícula, SOAT, Revisión técnica vehicular, Póliza de seguro, Permiso de operación, Seguro de carga, Otro;
--                     chofer = Licencia de conducir (tipo E), Certificado médico, Carnet de acceso al puerto, Certificado de antecedentes, Curso de capacitación, Otro.
-- Idempotente (se puede ejecutar más de una vez). Deshacer: 33-documentos-rollback.sql.

create table if not exists documentos (
  id        text primary key default nuevo_id(),
  ent       text not null check (ent in ('placa', 'chofer')),
  ent_id    text not null,
  tipo      text not null,
  numero    text not null default '',
  emision   date,
  vence     date not null,
  enlace    text not null default '',
  nota      text not null default '',
  creado    timestamptz not null default now(),
  por       text not null default ''
);
create unique index if not exists documentos_uno on documentos (ent, ent_id, lower(tipo));
create index if not exists documentos_vence on documentos (vence);
alter table documentos enable row level security;
revoke all on documentos from anon, authenticated;

create or replace function f_documentos_tipos(p_ent text) returns text[] language sql immutable as $$
  select case p_ent
    when 'placa'  then array['Matrícula','SOAT','Revisión técnica vehicular','Póliza de seguro','Permiso de operación','Seguro de carga','Otro']
    when 'chofer' then array['Licencia de conducir','Certificado médico','Carnet de acceso al puerto','Certificado de antecedentes','Curso de capacitación','Otro']
    else array[]::text[] end
$$;

create or replace function f_documentos_listar() returns jsonb language sql stable as $$
  select jsonb_build_object(
    'hoy', to_char((now() at time zone 'America/Guayaquil')::date, 'YYYY-MM-DD'),
    'tipos', jsonb_build_object('placa', to_jsonb(f_documentos_tipos('placa')), 'chofer', to_jsonb(f_documentos_tipos('chofer'))),
    'docs', coalesce((
      select jsonb_agg(jsonb_build_object(
          'id', d.id, 'ent', d.ent, 'ent_id', d.ent_id, 'nombre', x.nombre, 'proyecto', x.proyecto, 'activo', x.activo,
          'tipo', d.tipo, 'numero', d.numero, 'emision', to_char(d.emision, 'YYYY-MM-DD'), 'vence', to_char(d.vence, 'YYYY-MM-DD'),
          'enlace', d.enlace, 'nota', d.nota) order by d.vence, x.nombre)
      from documentos d
      join (select 'placa' as ent, id, trim(placa) as nombre, proyecto, habilitada as activo from placas
            union all
            select 'chofer', id, trim(nombre), proyecto, habilitada from choferes) x on x.ent = d.ent and x.id = d.ent_id), '[]'::jsonb),
    'placas', coalesce((select jsonb_agg(jsonb_build_object('id', id, 'nombre', trim(placa), 'proyecto', proyecto, 'activo', habilitada) order by trim(placa)) from placas), '[]'::jsonb),
    'choferes', coalesce((select jsonb_agg(jsonb_build_object('id', id, 'nombre', trim(nombre), 'proyecto', proyecto, 'activo', habilitada) order by trim(nombre)) from choferes), '[]'::jsonb))
$$;

create or replace function f_documento_guardar(a jsonb) returns jsonb language plpgsql as $$
declare
  id_ text := nullif(a ->> 'id', ''); ent_ text := coalesce(a ->> 'ent', ''); eid text := coalesce(a ->> 'ent_id', '');
  tipo_ text := btrim(coalesce(a ->> 'tipo', '')); num text := btrim(coalesce(a ->> 'numero', ''));
  enl text := btrim(coalesce(a ->> 'enlace', '')); nota_ text := btrim(coalesce(a ->> 'nota', ''));
  em date; ve date; nom text; viejo documentos;
begin
  if ent_ not in ('placa', 'chofer') then perform e('Elige si el documento es de una placa o de un chofer.'); end if;
  if ent_ = 'placa' then select trim(placa) into nom from placas where id = eid;
  else select trim(nombre) into nom from choferes where id = eid; end if;
  if nom is null then perform e('Elige la ' || case ent_ when 'placa' then 'placa' else 'persona' end || ' del documento.'); end if;
  if not (tipo_ = any (f_documentos_tipos(ent_))) then perform e('Elige un tipo de documento de la lista.'); end if;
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
  if exists (select 1 from documentos where ent = ent_ and ent_id = eid and lower(tipo) = lower(tipo_) and id is distinct from id_) then
    perform e(nom || ' ya tiene registrado «' || tipo_ || '». Edítalo para renovarlo.');
  end if;
  if id_ is null then
    insert into documentos (ent, ent_id, tipo, numero, emision, vence, enlace, nota, por) values (ent_, eid, tipo_, num, em, ve, enl, nota_, actor());
    perform audit('documentos', 'nuevo · ' || nom || ' · ' || tipo_ || ' · vence ' || to_char(ve, 'DD/MM/YYYY'));
  else
    update documentos set ent = ent_, ent_id = eid, tipo = tipo_, numero = num, emision = em, vence = ve, enlace = enl, nota = nota_, por = actor() where id = id_;
    perform audit('documentos', 'editado · ' || nom || ' · ' || tipo_ || ' · vence ' || to_char(ve, 'DD/MM/YYYY'));
  end if;
  return f_documentos_listar();
end $$;

create or replace function f_documento_borrar(p_id text) returns jsonb language plpgsql as $$
declare d documentos; nom text;
begin
  select * into d from documentos where id = p_id;
  if d.id is not null then
    if d.ent = 'placa' then select trim(placa) into nom from placas where id = d.ent_id; else select trim(nombre) into nom from choferes where id = d.ent_id; end if;
    delete from documentos where id = p_id;
    perform audit('documentos', 'eliminado · ' || coalesce(nom, d.ent_id) || ' · ' || d.tipo);
  end if;
  return f_documentos_listar();
end $$;

revoke all on function f_documentos_tipos(text) from public, anon, authenticated;
revoke all on function f_documentos_listar() from public, anon, authenticated;
revoke all on function f_documento_guardar(jsonb) from public, anon, authenticated;
revoke all on function f_documento_borrar(text) from public, anon, authenticated;

-- Despacho puede ver los documentos (solo lectura): permiso 'documentos' en auth().
do $$
declare d text := pg_get_functiondef('public.auth(text,text)'::regprocedure); viejo text := E'''recursos'']';
begin
  if d like E'%''recursos'',''documentos''%' then return; end if;
  if (length(d) - length(replace(d, viejo, ''))) <> length(viejo) then raise exception 'marcador auth no único'; end if;
  execute replace(d, viejo, E'''recursos'',''documentos'']');
end $$;

do $$
declare d text := pg_get_functiondef('public.api_core(text,jsonb)'::regprocedure); m text := E'  when ''api_logError'' then';
begin
  if d like '%api_documentoGuardar%' then return; end if;
  if (length(d) - length(replace(d, m, ''))) <> length(m) then raise exception 'marcador no único'; end if;
  d := replace(d, m, E'  when ''api_documentos'' then perform auth(a ->> 0, ''documentos''); return f_documentos_listar();\n'
    || E'  when ''api_documentoGuardar'' then perform auth(a ->> 0); return f_documento_guardar(coalesce(a -> 1, ''{}''));\n'
    || E'  when ''api_documentoBorrar'' then perform auth(a ->> 0); return f_documento_borrar(a ->> 1);\n' || m);
  execute d;
end $$;
