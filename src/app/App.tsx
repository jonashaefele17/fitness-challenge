import { AppGate } from './AppGate';
import { ErrorBoundary } from './ErrorScreen';
import { Providers } from './providers';

export function App() {
  return (
    <ErrorBoundary>
      <Providers>
        <AppGate />
      </Providers>
    </ErrorBoundary>
  );
}
