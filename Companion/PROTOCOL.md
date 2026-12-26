# Shelf protocol, version 1

A read-only protocol that lets a paired phone list and read Markdown files from the Mac app over the local network.

## Pairing

The Mac creates a random 16-byte device ID and a random 32-byte secret for each phone and shows them in a QR code:

    mdshelf://pair?d=<base64url(JSON)>

    {"v":1,"sid":"<server id>","name":"<Mac name>","hosts":["192.168.1.5"],"port":47391,"did":"<hex>","key":"<base64url, 32 bytes>"}

A code that has not been used within 10 minutes stops working. Removing a phone on the Mac deletes its secret.
The service is advertised with Bonjour as `_mdshelf._tcp`; the instance name is the server ID.

## Handshake

1. Phone to Mac, 85 bytes: `"MDS1"`, device ID (16), ephemeral P-256 public key (65, uncompressed).
2. Mac to phone, 69 bytes: `"MDS1"`, ephemeral P-256 public key (65). The Mac closes the connection if the device ID is unknown.
3. Both sides compute
   - `salt = SHA-256(message 1 || message 2)`
   - `ikm = ECDH x-coordinate (32) || pairing secret (32)`
   - `c2s = HKDF-SHA256(ikm, salt, "mdshelf c2s", 32)`
   - `s2c = HKDF-SHA256(ikm, salt, "mdshelf s2c", 32)`

Only a holder of the pairing secret can produce or read a frame, and recorded traffic stays unreadable if the secret leaks later.

## Frames

`length (4, big endian) || AES-256-GCM ciphertext || tag (16)`. The nonce is 4 zero bytes and a 64-bit big-endian counter, one per direction, starting at 0. A frame that fails to authenticate closes the connection.
A request frame is at most 64 KiB, a response at most 32 MiB.

The plaintext is `header length (4, big endian) || JSON header || body`.

## Requests

One response per request, in order. Errors are `{"ok":false,"error":"<code>"}` with `unknown`, `denied`, `too-large`, `unreadable` or `bad-request`.

| op | fields | response |
|----|--------|----------|
| `hello` | `device` | `name` |
| `recents` | | `items`: `id`, `name`, `folder`, `modified`, `size` |
| `roots` | | `items`: `id`, `name` |
| `list` | `id` of a folder | `items`: `id`, `name`, `dir`, `modified`, `size` |
| `file` | `id` | `id`, `name`, `modified`; body is UTF-8 Markdown |
| `asset` | `id` of a document, relative `path` | `mime`; body is the image |
| `link` | `id` of a document, relative `path` | `id`, `name` of the linked document |

There is no write operation. Files are limited to the recent documents and to Markdown files inside project folders opened on the Mac. Assets are limited to images inside the document's folder or its project folder. Symbolic links are resolved before these checks.
