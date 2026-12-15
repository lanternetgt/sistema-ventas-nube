import { useEffect, useRef, useState } from 'react'

/**
 * Cámara dentro de la página (celular o computadora). Usa la cámara trasera si existe.
 * onCaptura(video) recibe el <video> para tomar el cuadro actual.
 * Si el navegador no permite la cámara, avisa con onError para usar el selector de archivos.
 */
export default function Camara({ onCaptura, onCerrar, onError }) {
  const video = useRef(null)
  const [listo, setListo] = useState(false)
  useEffect(() => {
    let stream
    let vivo = true
    if (!navigator.mediaDevices?.getUserMedia) {
      onError?.('Este navegador no permite usar la cámara aquí.')
      return
    }
    navigator.mediaDevices
      .getUserMedia({ video: { facingMode: { ideal: 'environment' }, width: { ideal: 1920 }, height: { ideal: 1080 } }, audio: false })
      .then((s) => {
        stream = s
        if (!vivo) return s.getTracks().forEach((t) => t.stop())
        video.current.srcObject = s
        return video.current.play().then(() => vivo && setListo(true))
      })
      .catch((e) => vivo && onError?.(e?.name === 'NotAllowedError' ? 'No se dio permiso para usar la cámara.' : 'No se pudo abrir la cámara.'))
    return () => {
      vivo = false
      stream?.getTracks().forEach((t) => t.stop())
    }
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [])
  return (
    <div className="overflow-hidden rounded-xl bg-black">
      <video ref={video} playsInline muted className="max-h-[55vh] w-full object-contain" />
      <div className="flex gap-2 bg-gray-900 p-3">
        <button type="button" onClick={onCerrar} className="flex-1 rounded-lg bg-gray-600 px-4 py-3 font-medium text-white hover:bg-gray-500">
          Cancelar
        </button>
        <button
          type="button"
          disabled={!listo}
          onClick={() => onCaptura(video.current)}
          className="flex-[2] rounded-lg bg-blue-500 px-4 py-3 font-medium text-white hover:bg-blue-600 disabled:bg-gray-500"
        >
          {listo ? '📸 Capturar' : 'Abriendo cámara…'}
        </button>
      </div>
    </div>
  )
}
