import {
  animate,
  motion,
  useMotionValue,
  useMotionValueEvent,
  useReducedMotion,
} from 'motion/react';
import { useEffect, useLayoutEffect, useRef, useState } from 'react';
import { flushSync } from 'react-dom';
import { cn, hapticTick } from '@/shared/lib';

/** Height of one value row in px (the wheel's step distance). */
const ITEM_PX = 30;
/** Values rendered above and below the current one. */
const RANGE = 40;
/** How far a flick carries (s): target = offset + velocity × power. */
const INERTIA_POWER = 0.25;

export interface NumberWheelProps {
  value: number | null;
  /** Shown greyed out (suggested from the last set/workout, not yet confirmed). */
  suggested: boolean;
  step: number;
  label: string;
  format: (value: number) => string;
  parse: (text: string) => number;
  onChange: (value: number) => void;
  /** Ignore touches (e.g. while the row's delete button is open), so the row can be swiped. */
  disabled?: boolean;
  /**
   * Where an empty wheel starts rolling from (it still shows "–" until moved). Without it
   * an empty wheel starts at 0, which is useless for values like a body weight.
   */
  emptyStart?: number;
  /** Lowest and highest value the wheel (and typing) allows. */
  min?: number;
  max?: number;
}

/**
 * iOS-style number wheel: the column follows the finger, neighbours fade in above and below,
 * a flick keeps spinning with momentum and snaps to the nearest step. Tap to type instead.
 * Swipe up increases the value.
 */
export function NumberWheel({
  value,
  suggested,
  step,
  label,
  format,
  parse,
  onChange,
  disabled = false,
  emptyStart = 0,
  min,
  max,
}: NumberWheelProps) {
  const [editing, setEditing] = useState(false);
  const [draft, setDraft] = useState('');
  const [spinning, setSpinning] = useState(false);
  const reduceMotion = useReducedMotion();
  // While a gesture (and its roll-out) runs, the column stays anchored to the value it
  // started from, even if the new value already arrived from outside. Afterwards it re-bases.
  const [anchor, setAnchor] = useState<number | null>(null);
  const base = anchor ?? value ?? emptyStart;
  const y = useMotionValue(0);
  // Steps we may go down before reaching 0 (or the lower bound), and up to the upper bound.
  const minIndex = Math.min(
    0,
    Math.max(
      -Math.floor(base / step + 1e-9),
      min === undefined ? -RANGE : Math.ceil((min - base) / step - 1e-9),
    ),
  );
  const maxIndex = Math.max(
    0,
    max === undefined ? RANGE : Math.min(RANGE, Math.floor((max - base) / step + 1e-9)),
  );

  // Three decimals: weight stacks go in steps of 0.625 kg.
  const round = (n: number) => Math.round(n * 1000) / 1000;
  const indexAt = (offset: number) => Math.round(-offset / ITEM_PX);
  const clampIndex = (index: number) => Math.min(maxIndex, Math.max(minIndex, index));
  const [lastIndex, setLastIndex] = useState(0);
  const inputRef = useRef<HTMLInputElement>(null);
  // The draft that was last reported, so the same text is not reported twice.
  const committedDraft = useRef<string | null>(null);
  // Whether a touch began since the field opened, to tell the opening tap's own click apart.
  const touchedSinceOpen = useRef(false);

  function commitDraft() {
    if (committedDraft.current === draft) return;
    committedDraft.current = draft;
    // An emptied field keeps the value it had (Number('') would be 0).
    if (draft.trim() === '') return;
    const parsed = parse(draft);
    if (Number.isFinite(parsed) && parsed >= 0) {
      onChange(Math.min(max ?? parsed, Math.max(min ?? parsed, parsed)));
    }
  }

  // iOS does not blur a text field when a button is tapped, so "Speichern" pressed with the
  // keyboard still open would run before the typed number was reported. A touch anywhere
  // outside the field reports it right away (pointerdown comes before the button's click);
  // the field closes on the click, when the tap's target is already decided.
  useEffect(() => {
    if (!editing) return;
    const outside = (event: Event) =>
      !(event.target instanceof Node && inputRef.current?.contains(event.target));
    const onPointerDown = (event: PointerEvent) => {
      touchedSinceOpen.current = true;
      if (outside(event)) commitDraft();
    };
    const onClick = (event: MouseEvent) => {
      // The tap that opened the field still ends in a click – on whatever is left under
      // the finger now that the wheel is gone. That one must not close the field again.
      if (!touchedSinceOpen.current) return;
      if (outside(event)) setEditing(false);
    };
    document.addEventListener('pointerdown', onPointerDown, true);
    document.addEventListener('click', onClick, true);
    return () => {
      document.removeEventListener('pointerdown', onPointerDown, true);
      document.removeEventListener('click', onClick, true);
    };
  });

  useMotionValueEvent(y, 'change', (latest) => {
    const index = indexAt(latest);
    if (index !== lastIndex) {
      setLastIndex(index);
      hapticTick();
    }
  });

  // Re-base without a visible jump: once the anchor is released, the column shows the new
  // value at offset 0 before the browser paints.
  useLayoutEffect(() => {
    if (anchor === null) y.set(0);
  }, [anchor, y]);

  // A press that did not turn into a drag is a tap.
  const dragged = useRef(false);

  // Opens the field and focuses it inside the touch's own event: iOS only brings up the
  // keyboard for a focus that happens during the tap. (Motion reports its onTap a frame
  // later, which left the field without keyboard until it was tapped a second time.)
  function startTyping() {
    touchedSinceOpen.current = false;
    committedDraft.current = null;
    flushSync(() => {
      setDraft(value === null ? '' : format(value));
      setEditing(true);
    });
    inputRef.current?.focus();
    inputRef.current?.select();
  }

  function startGesture() {
    dragged.current = true;
    setSpinning(true);
    // Grabbing a still-rolling wheel continues from where it is.
    setAnchor((current) => current ?? value ?? emptyStart);
  }

  function settle(velocity: number) {
    // Decide the target right away (same projection the roll-out uses) and report it
    // immediately, so ticking the set during the roll-out already saves the new number.
    const targetIndex = clampIndex(indexAt(y.get() + velocity * INERTIA_POWER));
    const target = round(base + targetIndex * step);
    if (targetIndex !== 0 && target !== value) onChange(target);
    const release = () => {
      setSpinning(false);
      setLastIndex(0);
      setAnchor(null);
    };
    if (reduceMotion) {
      release();
      return;
    }
    void animate(y, -targetIndex * ITEM_PX, {
      type: 'inertia',
      velocity,
      power: INERTIA_POWER,
      timeConstant: 180,
      modifyTarget: () => -targetIndex * ITEM_PX,
      onComplete: release,
    });
  }

  if (editing) {
    return (
      <input
        ref={inputRef}
        autoFocus
        aria-label={label}
        inputMode="decimal"
        value={draft}
        onChange={(event) => {
          setDraft(event.target.value);
        }}
        onBlur={() => {
          commitDraft();
          setEditing(false);
        }}
        onKeyDown={(event) => {
          if (event.key === 'Enter') event.currentTarget.blur();
        }}
        className="h-wheel w-16 rounded-sm bg-surface-3 text-center text-body tabular-nums focus:outline-none"
      />
    );
  }

  const items = [];
  for (let index = Math.max(minIndex, -RANGE); index <= maxIndex; index++) {
    items.push(index);
  }

  return (
    <div
      role="spinbutton"
      aria-label={label}
      aria-valuenow={value ?? undefined}
      aria-valuetext={value === null ? 'leer' : format(value)}
      data-wheel={disabled ? undefined : ''}
      aria-disabled={disabled || undefined}
      className={cn(
        'relative h-wheel w-16 overflow-hidden rounded-sm wheel-mask select-none',
        disabled ? 'pointer-events-none' : 'touch-none',
        spinning && 'bg-surface-3',
      )}
      onPointerDown={() => {
        dragged.current = false;
      }}
      onPointerUp={(event) => {
        if (!event.isPrimary || dragged.current || spinning) return;
        startTyping();
      }}
    >
      <motion.div
        className="absolute inset-x-0 top-1/2"
        style={{ y }}
        drag="y"
        dragMomentum={false}
        dragElastic={0.15}
        onDragStart={startGesture}
        onDragEnd={(_, info) => {
          settle(info.velocity.y);
        }}
      >
        {items.map((index) => (
          <div
            key={index}
            className={cn(
              'absolute inset-x-0 flex items-center justify-center tabular-nums',
              index === lastIndex
                ? cn('text-body font-semibold', suggested && !spinning && 'text-text-muted')
                : 'text-subhead text-text-subtle',
            )}
            style={{ height: ITEM_PX, top: index * ITEM_PX - ITEM_PX / 2 }}
          >
            {value === null && index === 0 ? '–' : format(round(base + index * step))}
          </div>
        ))}
      </motion.div>
    </div>
  );
}
