// Reduce una imagen antes de subirla (ahorra espacio y tráfico de Supabase).
// Fondos: JPG de hasta 1920 px. Logos: PNG de hasta 512 px (conserva transparencia).
//
// Seguridad: TODA imagen se vuelve a dibujar en un lienzo y se guarda como píxeles nuevos.
// Así no viaja nada del archivo original: ni código escondido (un SVG es texto y puede
// llevar <script>), ni datos agregados al final del archivo, ni la ubicación GPS de la cámara.
// Los SVG también se convierten a PNG: el navegador los dibuja como imagen, sin ejecutar
// su código, y lo que se sube es solo el dibujo.
export async function prepararImagen(archivo, { maxLado = 1920, tipo = 'image/jpeg', calidad = 0.82 } = {}) {
  const esSvg = archivo.type === 'image/svg+xml' || /\.svg$/i.test(archivo.name || '')
  const url = URL.createObjectURL(esSvg ? new Blob([archivo], { type: 'image/svg+xml' }) : archivo)
  try {
    const img = await new Promise((ok, mal) => {
      const i = new Image()
      i.onload = () => ok(i)
      i.onerror = () => mal(new Error('No se pudo leer la imagen'))
      i.src = url
    })
    // Un SVG sin tamaño propio se dibuja al tamaño máximo pedido
    const ancho = img.naturalWidth || (esSvg ? maxLado : 0)
    const alto = img.naturalHeight || (esSvg ? maxLado : 0)
    if (!ancho || !alto) throw new Error('No se pudo leer la imagen')
    const escala = esSvg ? maxLado / Math.max(ancho, alto) : Math.min(1, maxLado / Math.max(ancho, alto))
    const c = document.createElement('canvas')
    c.width = Math.max(1, Math.round(ancho * escala))
    c.height = Math.max(1, Math.round(alto * escala))
    const ctx = c.getContext('2d')
    if (tipo === 'image/jpeg') {
      ctx.fillStyle = '#ffffff' // JPG no tiene transparencia
      ctx.fillRect(0, 0, c.width, c.height)
    }
    ctx.drawImage(img, 0, 0, c.width, c.height)
    let blob
    try {
      blob = await new Promise((ok, mal) => c.toBlob((b) => (b ? ok(b) : mal(new Error('vacía'))), tipo, calidad))
    } catch {
      throw new Error('Esta imagen no se pudo convertir. Guárdala como PNG o JPG e intenta de nuevo.')
    }
    return blob
  } finally {
    URL.revokeObjectURL(url)
  }
}

/**
 * Comprime una foto (de la cámara o de un archivo) para guardarla como comprobante.
 * - Corrige la rotación de las fotos de celular (EXIF).
 * - Reduce el lado mayor a `maxLado` px y baja la calidad JPEG hasta quedar
 *   por debajo de `maxKB` (normalmente 100–250 KB en lugar de 3–8 MB).
 * fuente: File/Blob o un <canvas>/<video> ya dibujado.
 * Devuelve { blob, ancho, alto, kb }.
 */
export async function comprimirFoto(fuente, { maxLado = 1280, maxKB = 220, calidad = 0.72, calidadMin = 0.4 } = {}) {
  let img
  let liberar = () => {}
  if (fuente instanceof Blob) {
    if (typeof createImageBitmap === 'function') {
      try {
        img = await createImageBitmap(fuente, { imageOrientation: 'from-image' })
        liberar = () => img.close?.()
      } catch {
        img = null
      }
    }
    if (!img) {
      const url = URL.createObjectURL(fuente)
      img = await new Promise((ok, mal) => {
        const i = new Image()
        i.onload = () => ok(i)
        i.onerror = () => mal(new Error('No se pudo leer la imagen. Usa una foto JPG o PNG.'))
        i.src = url
      })
      liberar = () => URL.revokeObjectURL(url)
    }
  } else {
    img = fuente
  }
  const w0 = img.videoWidth || img.naturalWidth || img.width
  const h0 = img.videoHeight || img.naturalHeight || img.height
  if (!w0 || !h0) throw new Error('La imagen está vacía')
  try {
    let lado = Math.min(maxLado, Math.max(w0, h0))
    let q = calidad
    for (let intento = 0; intento < 8; intento++) {
      const esc = lado / Math.max(w0, h0)
      const c = document.createElement('canvas')
      c.width = Math.round(w0 * esc)
      c.height = Math.round(h0 * esc)
      const ctx = c.getContext('2d')
      ctx.fillStyle = '#fff' // fondo blanco para PNG con transparencia
      ctx.fillRect(0, 0, c.width, c.height)
      ctx.drawImage(img, 0, 0, c.width, c.height)
      const blob = await new Promise((ok) => c.toBlob(ok, 'image/jpeg', q))
      if (!blob) throw new Error('El navegador no pudo comprimir la foto')
      if (blob.size <= maxKB * 1024 || intento === 7) return { blob, ancho: c.width, alto: c.height, kb: Math.round(blob.size / 1024) }
      if (q > calidadMin + 0.05) q = Math.max(calidadMin, q - 0.1)
      else lado = Math.round(lado * 0.85)
    }
  } finally {
    liberar()
  }
}

export const tamano = (bytes) => (bytes >= 1024 * 1024 ? `${(bytes / 1024 / 1024).toFixed(1)} MB` : `${Math.round(bytes / 1024)} KB`)
