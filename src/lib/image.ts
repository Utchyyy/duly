// Photos are shrunk on the phone before they are kept or sent. A camera file is 3 to 6 MB; the work is just as clear at 1600 px,
// which is a few hundred KB, so a visit's photos stay small to send, to show and to store.

export const PHOTO_MAX_EDGE = 1600
export const PHOTO_QUALITY = 0.8

/** The size to draw a picture at so its longer edge is at most `max`; never larger than the original. */
export function fitWithin(width: number, height: number, max: number = PHOTO_MAX_EDGE): { width: number; height: number } {
  if (!(width > 0) || !(height > 0)) return { width: 0, height: 0 }
  const longest = Math.max(width, height)
  if (longest <= max) return { width: Math.round(width), height: Math.round(height) }
  const scale = max / longest
  return { width: Math.max(1, Math.round(width * scale)), height: Math.max(1, Math.round(height * scale)) }
}

/**
 * A smaller JPEG of the photo, or the original if it cannot be shrunk (no canvas, a format the browser cannot read) or
 * shrinking would not make it smaller. Orientation is applied, so the result needs no rotation metadata.
 */
export async function shrinkPhoto(file: File): Promise<Blob> {
  try {
    if (typeof createImageBitmap !== 'function' || typeof document === 'undefined') return file
    const bitmap = await createImageBitmap(file, { imageOrientation: 'from-image' })
    const { width, height } = fitWithin(bitmap.width, bitmap.height)
    if (width === 0) return file
    const canvas = document.createElement('canvas')
    canvas.width = width
    canvas.height = height
    const ctx = canvas.getContext('2d')
    if (!ctx) return file
    ctx.drawImage(bitmap, 0, 0, width, height)
    bitmap.close?.()
    const out = await new Promise<Blob | null>((resolve) => canvas.toBlob(resolve, 'image/jpeg', PHOTO_QUALITY))
    canvas.width = 0 // let the phone release the pixels at once
    canvas.height = 0
    return out && out.size > 0 && out.size < file.size ? out : file
  } catch {
    return file
  }
}
