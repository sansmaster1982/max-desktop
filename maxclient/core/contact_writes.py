"""In-memory reconciliation records shared by contact cards and block controls."""

from dataclasses import dataclass, field


@dataclass
class ContactWrites:
    # Use the owner as well as the peer, so a reconnect can recover a previous
    # outcome without blocking a new account or overwriting its evidence.
    profiles: dict = field(default_factory=dict)
    blocks: dict = field(default_factory=dict)

    def pending(self, key):
        return key in self.profiles or key in self.blocks


def contact_writes(service):
    """Access records under the service metadata lock, never over network I/O."""
    with service._metadata_lock:
        writes = getattr(service, '_contact_writes', None)
        if writes is None:
            service._contact_writes = writes = ContactWrites()
        return writes
