export interface ProfilePhotoTicket {
  sequence: number;
  userId: number;
  client: Object;
}

/**
 * Guards asynchronous avatar selection, downloading, scaling, and upload tasks
 * against page dismissal, superseding picks, and mid-flight account switches.
 */
export class ProfilePhotoTaskGuard {
  private seq: number = 0;

  begin(userId: number, client: Object): ProfilePhotoTicket {
    const sequence: number = ++this.seq;
    return { sequence, userId, client };
  }

  invalidate(): void {
    this.seq++;
  }

  isCurrent(ticket: ProfilePhotoTicket, activeUserId: number, activeClient: Object): boolean {
    return ticket.sequence === this.seq && ticket.userId > 0 &&
      ticket.userId === activeUserId && ticket.client === activeClient;
  }
}
