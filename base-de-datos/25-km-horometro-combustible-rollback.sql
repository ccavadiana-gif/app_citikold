-- Rollback de 25-km-horometro-combustible.sql (correr un domingo, igual que el cambio).
-- Deja api_core y f_turno_iniciar como antes. Las columnas y la tabla tanqueos NO se borran (son aditivas y guardan datos);
-- si de verdad se quieren quitar: drop table tanqueos; alter table jornadas drop column tanque_lleno; alter table placas drop column capacidad_tanque;

create or replace function f_turno_iniciar(a jsonb) returns jsonb language plpgsql set search_path to 'public', 'extensions' as $$
declare cid text := a ->> 0; c choferes := chk(a ->> 0, a ->> 1); ck text; nov text := left(trim(coalesce(a ->> 3, '')), 300); t viajes;
begin
  ck := checklist_txt(a -> 2, nov);
  select * into t from viajes where chofer_id = cid and estado = 'activo' and paso = 0 order by creado desc limit 1;
  if t.id is null then perform e('Despacho aún no te asignó una unidad.'); end if;
  perform jornada_abrir(cid, c.nombre, t.placa_id, t.placa, t.proyecto, 'directo', '', ck, nov);
  return driver_state(cid);
end $$;

do $$
declare d text := pg_get_functiondef('public.api_core(text,jsonb)'::regprocedure);
        nuevo text := 'perform f_jornada_finalizar(a);';
        viejo text := E'if (jornada_activa(a ->> 0)).id is not null then perform f_jornada_cerrar((jornada_activa(a ->> 0)).id); end if;';
begin
  d := replace(d, nuevo, viejo);
  d := replace(d, E'  when ''api_tanqueo'' then return f_tanqueo(a);\n', '');
  d := replace(d, E'  when ''api_lecturaRef'' then perform chk(a ->> 0, a ->> 1); return lec_ref(a ->> 2);\n', '');
  execute d;
end $$;
