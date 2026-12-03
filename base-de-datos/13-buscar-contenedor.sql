-- Buscar contenedor (pestaña Historial): todos los movimientos de un contenedor en la app (tabla viajes)
-- y, solo para el administrador, en el histórico del Forms (tabla historico_forms, 22/09 al 15/11/2026).
-- Solo consulta: no escribe nada, no toca Facturación, Resumen, Estadísticas, Conciliación ni el puente.
-- Aditivo: 1 función nueva + 1 caso nuevo en api_core. Requiere haber ejecutado antes 12-historico-forms.sql.

-- q: número completo o parcial (se ignoran espacios, guiones y mayúsculas). conForms: incluir el histórico del Forms.
create or replace function f_buscar_contenedor(q text, con_forms boolean) returns jsonb language plpgsql stable as $$
declare
  k text := norm(q);
  r jsonb;
begin
  if length(k) < 4 then perform e('Escribe al menos 4 letras o números del contenedor.'); end if;
  with m as (
    select 'App' fuente, v.id, coalesce(v.t1, v.creado) fecha, v.t6 fin, v.estado, v.turno, v.placa, v.chofer, v.operacion,
           v.origen, v.destino, v.contenedor, v.medida, v.observaciones obs, false rep
    from viajes v
    where v.estado in ('finalizado', 'activo') and norm(v.contenedor) like '%' || k || '%'
    union all
    select 'Forms', h.id, coalesce(h.t1, h.t2, h.fecha), coalesce(h.t6, h.fecha), 'finalizado', h.turno, h.placa,
           coalesce(nullif(h.chofer, ''), h.chofer_form), '', h.origen, h.destino, h.contenedor, h.medida, h.observacion, h.repetido
    from historico_forms h
    where con_forms and norm(h.contenedor) like '%' || k || '%'
  )
  select jsonb_build_object(
    'q', k,
    'total', (select count(*) from m),
    'forms', con_forms,
    'filas', (select coalesce(jsonb_agg(jsonb_build_object('fuente', fuente, 'id', id, 'fecha', ms(fecha), 'fin', ms(fin), 'estado', estado,
                       'turno', turno, 'placa', placa, 'chofer', chofer, 'operacion', operacion, 'origen', origen, 'destino', destino,
                       'contenedor', contenedor, 'medida', medida, 'obs', obs, 'rep', rep) order by fecha, id), '[]')
              from (select * from m order by fecha, id limit 500) y)
  ) into r;
  return r;
end $$;
revoke all on function f_buscar_contenedor(text, boolean) from public, anon, authenticated;

-- api_core: se agrega el caso sin reescribir el resto de la función.
-- Lo usan administrador y despacho (los dos ven Historial); el Forms solo lo ve el administrador. Es de consulta: no hace fila.
do $$
declare d text := pg_get_functiondef('public.api_core(text,jsonb)'::regprocedure); m1 text := E'  when ''api_historicoForms'' then'; m2 text := '''api_historicoForms'',''api_conciliacion''';
begin
  if d like '%api_buscarContenedor%' then return; end if;
  if (length(d) - length(replace(d, m1, ''))) <> length(m1) then raise exception 'marcador 1 no único (¿ejecutaste 12-historico-forms.sql?)'; end if;
  if (length(d) - length(replace(d, m2, ''))) <> length(m2) then raise exception 'marcador 2 no único (¿ejecutaste 12-historico-forms.sql?)'; end if;
  d := replace(d, m2, '''api_historicoForms'',''api_buscarContenedor'',''api_conciliacion''');
  d := replace(d, m1, E'  when ''api_buscarContenedor'' then\n'
    || E'    u := acceso(a ->> 0);\n'
    || E'    if u.rol not in (''admin'', ''despacho'') then perform e(''Tu usuario no tiene permiso para esta acción.''); end if;\n'
    || E'    return f_buscar_contenedor(a ->> 1, u.rol = ''admin'');\n' || m1);
  execute d;
end $$;
