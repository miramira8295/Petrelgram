import { TdClient } from '../tdkit/TdClient';

// A reopened chat has a new MessageStore but still writes to the same TDLib client and scope.
export interface PendingDraftClear {
  client: TdClient;
  chatId: number;
  scope: string;
  submitted: boolean;
}

const pendingDraftClears: Set<PendingDraftClear> = new Set<PendingDraftClear>();

export function beginPendingDraftClear(client: TdClient, chatId: number, scope: string): PendingDraftClear {
  const pending: PendingDraftClear = { client, chatId, scope, submitted: false };
  pendingDraftClears.add(pending);
  return pending;
}

function matchesScope(pending: PendingDraftClear, client: TdClient, chatId: number, scope: string): boolean {
  return pending.client === client && pending.chatId === chatId && pending.scope === scope;
}

export function hasPendingDraftClear(client: TdClient, chatId: number, scope: string): boolean {
  for (const pending of pendingDraftClears) {
    if (matchesScope(pending, client, chatId, scope)) { return true; }
  }
  return false;
}

export function supersedePendingDraftClears(client: TdClient, chatId: number, scope: string): void {
  for (const pending of pendingDraftClears) {
    if (!pending.submitted && matchesScope(pending, client, chatId, scope)) {
      pendingDraftClears.delete(pending);
    }
  }
}

export function commitPendingDraftClear(pending: PendingDraftClear): boolean {
  if (!pendingDraftClears.has(pending)) { return false; }
  pending.submitted = true;
  return true;
}

export function endPendingDraftClear(pending: PendingDraftClear): void {
  pendingDraftClears.delete(pending);
}
