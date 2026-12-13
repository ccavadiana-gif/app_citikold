-- 26 · Rentabilidad por turno y unidad (solo lectura + parámetros editables por el administrador)
-- Requiere 25-km-horometro-combustible.sql (tabla tanqueos y columnas km/horómetro/tanque_lleno).
-- Aplicar DESPUÉS de la 25 y, por tocar api_core, en domingo. Es idempotente.
-- Rollback: 26-rentabilidad-turno-rollback.sql

-- Parámetros por defecto del modelo (se pueden cambiar desde la app; se guardan en config.datos -> 'rentabTurno')
create or replace function rt_par_def() returns jsonb language sql immutable set search_path to 'public', 'extensions' as $$
  select '{"unidades":5,"dias":26,"horasTurno":12,"turnos":2,"horasMeta":22,"tarifaHora":23,"movHora":2,
           "diesel":3.06,"galHora":4,"llantaPrecio":480,"llantas":10,"llantaKm":70000,
           "nominaOp":17849.90,"nominaAdm":4950.55,"deprec":2483.35,"seguro":1039.55,"gps":0,"rtv":0,"mantHora":0}'::jsonb $$;

create or replace function rt_par() returns jsonb language sql stable set search_path to 'public', 'extensions' as $$
  select rt_par_def() || coalesce((select datos -> 'rentabTurno' from config where id = 1), '{}'::jsonb) $$;

-- Lectura: jornadas de los últimos 60 días con km, horómetro, tanqueos y movimientos.
-- Costos y tarifas solo para admin, jefatura y gerencia; despacho ve únicamente lo operativo.
create or replace function f_rentab_turno(a jsonb) returns jsonb language plpgsql set search_path to 'public', 'extensions' as $$
declare u accesos := acceso(a ->> 0); rows jsonb; tq jsonb; ver_costos boolean;
begin
  if u.rol not in ('admin', 'despacho', 'jefatura', 'gerencia') then perform e('Tu usuario no tiene permiso para esta pantalla.'); end if;
  ver_costos := u.rol in ('admin', 'jefatura', 'gerencia');
  select coalesce(jsonb_agg(x.r order by x.o desc), '[]'::jsonb) into rows from (
    select j.inicio as o, jsonb_build_array(
      j.id,
      to_char(j.inicio at time zone 'America/Guayaquil', 'YYYY-MM-DD'),
      j.turno, j.placa, trim(j.chofer),
      to_char(j.inicio at time zone 'America/Guayaquil', 'YYYY-MM-DD"T"HH24:MI'),
      to_char(j.fin at time zone 'America/Guayaquil', 'YYYY-MM-DD"T"HH24:MI'),
      j.estado, j.km_ini, j.hor_ini, j.km_fin, j.hor_fin, j.tanque_lleno,
      coalesce((select sum(t.galones) from tanqueos t where t.jornada_id = j.id), 0),
      case when ver_costos then coalesce((select sum(t.costo) from tanqueos t where t.jornada_id = j.id), 0) else null end,
      (select count(*) from tanqueos t where t.jornada_id = j.id),
      (select t.lleno from tanqueos t where t.jornada_id = j.id order by t.creado desc limit 1),
      (select count(*) from viajes v where v.jornada_id = j.id and v.t6 is not null),
      (select p.capacidad_tanque from placas p where p.id = j.placa_id or upper(trim(p.placa)) = upper(trim(j.placa)) order by (p.id = j.placa_id) desc limit 1)
    ) as r
    from jornadas j where j.inicio > now() - interval '60 days' order by j.inicio desc limit 1500) x;
  select coalesce(jsonb_agg(jsonb_build_array(t.jornada_id, to_char(t.creado at time zone 'America/Guayaquil', 'YYYY-MM-DD"T"HH24:MI'), t.galones,
           case when ver_costos then t.costo else null end, t.lleno, t.placa, trim(t.chofer)) order by t.creado desc), '[]'::jsonb) into tq
    from tanqueos t where t.creado > now() - interval '60 days';
  return jsonb_build_object('rows', rows, 'tq', tq, 'rol', u.rol, 'par', case when ver_costos then rt_par() else null end);
end $$;

-- Escritura: solo administrador (auth sin permiso). Jefatura, gerencia y despacho no pueden cambiar parámetros.
create or replace function f_rentab_turno_par(a jsonb) returns jsonb language plpgsql set search_path to 'public', 'extensions' as $$
declare u accesos := auth(a ->> 0); n jsonb := coalesce(a -> 1, '{}'::jsonb); k text; v numeric; nuevo jsonb := '{}'::jsonb; def jsonb := rt_par_def();
begin
  if u.rol <> 'admin' then perform e('Solo el administrador puede cambiar los parámetros.'); end if;
  for k in select jsonb_object_keys(def) loop
    if n ? k then
      if jsonb_typeof(n -> k) not in ('number', 'string') then perform e('Valor no válido en ' || k || '.'); end if;
      begin v := replace(trim(n ->> k), ',', '.')::numeric; exception when others then perform e('Valor no válido en ' || k || '.'); end;
      if v < 0 or v > 1000000 then perform e('Valor fuera de rango en ' || k || '.'); end if;
      if k in ('unidades', 'dias', 'horasTurno', 'turnos', 'horasMeta', 'movHora', 'llantas', 'llantaKm') and v <= 0 then perform e(k || ' debe ser mayor que 0.'); end if;
      nuevo := nuevo || jsonb_build_object(k, v);
    end if;
  end loop;
  update config set datos = jsonb_set(datos, '{rentabTurno}', coalesce(datos -> 'rentabTurno', '{}'::jsonb) || nuevo, true) where id = 1;
  perform audit('rentabTurno', 'Cambió parámetros de rentabilidad por turno');
  return rt_par();
end $$;

-- api_core
do $$
declare d text := pg_get_functiondef('public.api_core(text,jsonb)'::regprocedure);
        lista text := E'''api_estadisticas'',''api_mantenimiento''';
        m text := E'  when ''api_facSemanaGuardar'' then';
begin
  if d like '%api_rentabTurno%' then return; end if;
  if (length(d) - length(replace(d, lista, ''))) <> length(lista) then raise exception 'lista de funciones de solo lectura no encontrada o repetida'; end if;
  if (length(d) - length(replace(d, m, ''))) <> length(m) then raise exception 'marcador api_facSemanaGuardar no único'; end if;
  d := replace(d, lista, E'''api_estadisticas'',''api_rentabTurno'',''api_mantenimiento''');
  d := replace(d, m, E'  when ''api_rentabTurno'' then return f_rentab_turno(a);\n  when ''api_rentabTurnoPar'' then return f_rentab_turno_par(a);\n' || m);
  execute d;
end $$;
