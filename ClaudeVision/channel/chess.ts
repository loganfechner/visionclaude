// Best move for a chess position, from Stockfish (brew install stockfish).
// The FEN comes from a model reading a photo, so it is checked before it reaches the
// engine's command stream, and Stockfish is started directly (argv array, no shell).

const FEN = /^[pnbrqkPNBRQK1-8/]+ [wb] (-|[KQkq]+) (-|[a-h][36])( \d+ \d+)?$/
// ponytail: fixed think time (about depth 16 on an M-series Mac), plenty for casual play; raise for deeper analysis
const THINK_MS = 300

/** Returns the move in UCI form, e.g. "g1f3". Throws with a readable reason otherwise. */
export async function bestMove(fen: string): Promise<string> {
  if (typeof fen !== 'string' || !FEN.test(fen)) throw new Error('not a valid FEN')
  const board = fen.split(' ')[0]
  if (!board.includes('K') || !board.includes('k')) throw new Error('position is missing a king')

  let proc
  try {
    proc = Bun.spawn(['stockfish'], { stdin: 'pipe', stdout: 'pipe', stderr: 'ignore' })
  } catch {
    throw new Error('Stockfish is not installed on this Mac (brew install stockfish)')
  }
  const giveUp = setTimeout(() => proc.kill(), 10_000)
  try {
    // stdin stays open until the answer arrives: Stockfish stops searching the moment it closes
    proc.stdin.write(`position fen ${fen}\ngo movetime ${THINK_MS}\n`)
    proc.stdin.flush()
    const decoder = new TextDecoder()
    let out = ''
    for await (const chunk of proc.stdout) {
      out += decoder.decode(chunk, { stream: true })
      const move = out.match(/^bestmove (\S+)/m)?.[1]
      if (move && move !== '(none)') return move
      if (move) break
    }
    throw new Error('engine found no legal move (the board was probably misread)')
  } finally {
    clearTimeout(giveUp)
    proc.kill()
  }
}

// Self-check: bun run chess.ts
if (import.meta.main) {
  const eq = (got: unknown, want: unknown, what: string) => {
    if (got !== want) throw new Error(`${what}: got ${got}, want ${want}`)
  }
  const fails = async (fen: string, what: string) => {
    let threw = false
    try { await bestMove(fen) } catch { threw = true }
    eq(threw, true, what)
  }
  eq(await bestMove('6k1/5ppp/8/8/8/8/8/R3K3 w - - 0 1'), 'a1a8', 'mate in one')
  eq((await bestMove('rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w KQkq -')).length, 4, 'start position, short FEN')
  await fails('8/8/8/8/8/8/8/K6k w - - 0 1\nquit', 'extra engine command is rejected')
  await fails("8/8/8/8/8/8/8/K6k w - - 0 1; touch /tmp/x", 'shell text is rejected')
  await fails('8/8/8/8/8/8/8/K7 w - - 0 1', 'missing king is rejected')
  await fails('7k/5Q2/6K1/8/8/8/8/8 b - - 0 1', 'stalemate has no move')
  console.log('chess.ts ok')
}
