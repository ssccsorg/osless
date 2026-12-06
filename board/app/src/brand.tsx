import type { Brand } from '@ssccsorg/skene-frame';

/** A frame opening onto nothing, which is the mark of a surface rather than of a product. */
const MARK = 'M5 5H27V27H5ZM16 5V27M5 16H27';

function Mark({ className }: { className?: string }) {
  return (
    <svg viewBox="0 0 32 32" role="img" aria-label="OSless" className={className}>
      <path d={MARK} fill="none" stroke="currentColor" strokeWidth={2} strokeLinejoin="round" />
    </svg>
  );
}

export const brand: Brand = {
  title: 'OSLESS',
  name: 'OSless',
  version: 'v0.1.0',
  layers: ['kernel', 'board', 'frame'],
  Mark,
  mark: { path: MARK, viewBox: 32 },
};
