import { load } from './badge.js'
async function example(bytes: Uint8Array) {
  const guest = await load(bytes)
  const text: string = guest.badge('Zoë', 41)
  const score: number | bigint = guest.class(9007199254740993n)
  const active: boolean = guest.flag(false)
  const label: string = guest.load(text, String(score))
  const value: number = guest.weight(1.25)
  guest.print(active ? label : String(value))
  // @ts-expect-error a numeric score is required
  guest.badge('Zoë', '41')
}
