import { supabase, convertirError } from './supabase'

// Carga una venta o cotización completa, en el formato que usan los recibos.
export async function cargarDocumento(tipo, id, productoPorId = new Map()) {
  const esVenta = tipo === 'venta'
  const tabla = esVenta ? 'ventas' : 'cotizaciones'
  const detalle = esVenta ? 'venta_detalle' : 'cotizacion_detalle'
  const { data, error } = await supabase
    .from(tabla)
    .select(`*, clientes(nombre, nit, telefono, direccion), usuarios:usuario_id(nombre), ${esVenta ? 'venta_detalle(id, venta_id, producto_id, descripcion, cantidad, cantidad_devuelta, precio_lista, precio_unitario, precio_final, subtotal)' : 'cotizacion_detalle(*)'}${esVenta ? '' : ', ventas(folio, estado, fecha)'}`)
    .eq('id', id)
    .single()
  if (error) throw convertirError(error)

  const lineas = data[detalle] || []
  return {
    tipo,
    id: data.id,
    folio: data.folio,
    fecha: data.fecha,
    estado: data.estado,
    // Para marcar el documento impreso como anulado
    anulacion: data.estado === 'ANULADA' ? { estado: 'ANULADA', motivo: data.motivo_anulacion || null, fecha: data.anulada_en || null } : null,
    cliente: data.clientes ? { id: data.cliente_id, ...data.clientes } : null,
    cliente_id: data.cliente_id,
    plan_cuotas_id: data.plan_cuotas_id,
    tipo_pago: data.tipo_pago,
    cuotas: data.cuotas ?? null,
    recargo: data.recargo,
    total: data.total,
    saldo_pendiente: data.saldo_pendiente,
    validez_dias: data.validez_dias,
    notas: esVenta ? (data.notas?.startsWith('Cotización ') ? null : data.notas) : data.notas,
    vendedor: data.usuarios?.nombre,
    motivo_anulacion: data.motivo_anulacion || null,
    convertida_en: data.venta_id || null,
    venta: data.ventas || null,
    origen_cotizacion: esVenta ? /^Cotización (\S+)/.exec(data.notas || '')?.[1] || null : null,
    items: lineas
      .sort((a, b) => (a.orden ?? 0) - (b.orden ?? 0))
      .map((l) => ({
        id: l.id,
        producto_id: l.producto_id,
        descripcion: l.descripcion,
        marca: productoPorId.get(l.producto_id)?.marca || null,
        codigo: productoPorId.get(l.producto_id)?.codigo || null,
        precio_lista: l.precio_lista == null ? null : Number(l.precio_lista),
        cantidad: Number(l.cantidad),
        cantidad_devuelta: Number(l.cantidad_devuelta || 0),
        precio_unitario: Number(l.precio_unitario),
        precio_final: Number(l.precio_final),
        subtotal: Number(l.subtotal),
      })),
  }
}
