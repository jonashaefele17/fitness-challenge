import { cleanup, fireEvent, render, screen } from '@testing-library/react';
import { useState } from 'react';
import { afterEach, describe, expect, it, vi } from 'vitest';
import { NumberWheel } from './NumberWheel';

afterEach(cleanup);

/** A wheel next to a save button, as in a set row or a sheet. */
function Harness({ onSave }: { onSave: (value: number | null) => void }) {
  const [value, setValue] = useState<number | null>(50);
  return (
    <>
      <NumberWheel
        value={value}
        suggested={false}
        step={2.5}
        label="Gewicht"
        format={String}
        parse={(text) => Number.parseFloat(text.replace(',', '.'))}
        onChange={setValue}
      />
      <button
        type="button"
        onClick={() => {
          onSave(value);
        }}
      >
        Speichern
      </button>
    </>
  );
}

async function openKeyboard() {
  const column = screen.getByRole('spinbutton').firstElementChild;
  if (!column) throw new Error('no wheel column');
  fireEvent.pointerDown(column, { isPrimary: true, button: 0, pointerId: 1 });
  fireEvent.pointerUp(column, { isPrimary: true, button: 0, pointerId: 1 });
  return screen.findByRole('textbox', { name: 'Gewicht' });
}

describe('NumberWheel typing', () => {
  it('reports the typed number when a button is tapped with the keyboard still open', async () => {
    const onSave = vi.fn();
    render(<Harness onSave={onSave} />);
    const input = await openKeyboard();
    fireEvent.change(input, { target: { value: '62,5' } });

    // iOS: the tap on the button does not blur the field.
    const save = screen.getByRole('button', { name: 'Speichern' });
    fireEvent.pointerDown(save);
    fireEvent.click(save);

    expect(onSave).toHaveBeenCalledWith(62.5);
    expect(screen.queryByRole('textbox')).toBeNull();
  });

  it('still reports on blur and only once', async () => {
    const onChange = vi.fn();
    render(
      <NumberWheel
        value={50}
        suggested={false}
        step={2.5}
        label="Gewicht"
        format={String}
        parse={Number.parseFloat}
        onChange={onChange}
      />,
    );
    const input = await openKeyboard();
    fireEvent.change(input, { target: { value: '55' } });
    fireEvent.pointerDown(document.body);
    fireEvent.blur(input);

    expect(onChange).toHaveBeenCalledTimes(1);
    expect(onChange).toHaveBeenCalledWith(55);
  });
});

describe('NumberWheel steps', () => {
  it('keeps three decimals for steps of 0.625', () => {
    render(
      <NumberWheel
        value={1.25}
        suggested={false}
        step={0.625}
        label="Gewicht"
        format={String}
        parse={Number}
        onChange={vi.fn()}
      />,
    );
    expect(screen.getByText('1.875')).toBeTruthy();
    expect(screen.getByText('0.625')).toBeTruthy();
  });
});

describe('NumberWheel tap', () => {
  it('focuses the field within the tap and keeps the old value when it is left empty', async () => {
    const onSave = vi.fn();
    render(<Harness onSave={onSave} />);
    const column = screen.getByRole('spinbutton').firstElementChild;
    if (!column) throw new Error('no wheel column');
    fireEvent.pointerDown(column, { isPrimary: true, button: 0, pointerId: 1 });
    fireEvent.pointerUp(column, { isPrimary: true, button: 0, pointerId: 1 });
    // Already there and focused when the event returns (iOS opens the keyboard only then).
    const field = screen.getByRole('textbox', { name: 'Gewicht' });
    expect(document.activeElement).toBe(field);

    fireEvent.change(field, { target: { value: '' } });
    fireEvent.blur(field);
    fireEvent.click(await screen.findByRole('button', { name: 'Speichern' }));
    expect(onSave).toHaveBeenCalledWith(50);
  });
});
