import sharp from 'sharp'
import type { APIRoute } from 'astro'

export const GET: APIRoute = async () => {
  const photo = await sharp('src/assets/photos/hero.jpg')
    .rotate().resize(1200, 630).jpeg({ quality: 90 }).toBuffer()
  return new Response(new Uint8Array(photo), { headers: { 'Content-Type': 'image/jpeg' } })
}
