import { Component, type ReactNode } from 'react';
import { Button } from '@/shared/ui';

/**
 * Shown when a screen crashes. An installed home-screen app has no reload button, so
 * without this a crash leaves a blank page until the app is closed by hand.
 */
export function ErrorScreen() {
  return (
    <div
      role="alert"
      className="flex min-h-dvh flex-col items-center justify-center gap-4 px-gutter pt-safe pb-safe text-center"
    >
      <h1 className="text-title-2 font-bold">Da ist etwas schiefgelaufen</h1>
      <p className="text-subhead text-text-muted">
        Deine Daten sind gespeichert. Lade die App neu, dann geht es weiter.
      </p>
      <Button
        size="lg"
        onClick={() => {
          window.location.reload();
        }}
      >
        Neu laden
      </Button>
    </div>
  );
}

/** Catches crashes above the router (providers, sign-in gate). */
export class ErrorBoundary extends Component<{ children: ReactNode }, { failed: boolean }> {
  override state = { failed: false };

  static getDerivedStateFromError() {
    return { failed: true };
  }

  override componentDidCatch(error: unknown) {
    console.error('The app crashed', error);
  }

  override render() {
    return this.state.failed ? <ErrorScreen /> : this.props.children;
  }
}
