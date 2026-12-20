import { days, memories, profile } from '../demo/life.json'

export { memories, profile }
const memory = (id: string) => memories.find(entry => entry.id === id)!
const day = (date: string) => days.find(entry => entry.dayKey === date)!
export const examples = [memory('voicemail'), memory('boats'), day('2026-12-20')]
export const columns = [memory('boats'), memory('umbrella'), day('2026-12-19')]
export const yearOf = (date: string) => Number(date.slice(0, 4))
export const paintings = import.meta.glob<ImageMetadata>('../demo/images/*.{jpg,jpeg,png,webp}', {
  import: 'default'
})
