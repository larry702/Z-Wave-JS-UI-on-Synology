// =============================================================================
// Z-WAVE JS UI — AUTOMATED BACKUP CLIENT
// =============================================================================
// Filename:      zwave-backup.mjs
// Revision:      R02
// Revision date: 24 December 2026
// Status:        GitHub publication candidate
//
// PURPOSE
//   Programmatic NVM and Store backups under Synology Task Scheduler.
//
// TESTED ENVIRONMENT (example; adapt host paths and container name)
//   Host: Synology DS1522+
//   Container: zwave_js_ui
//   Application: Z-Wave JS UI v11.28.1
//   Node.js: v24.22.1
//   Controller: Home Assistant Connect ZWA-2
//   Installation: /volume1/docker/scripts/zwave-backup.mjs
//   Encoding: UTF-8 without BOM; Unix (LF)
//
// FUNCTIONALITY
//   Authenticate, check readiness, generate NVM and Store backups,
//   and return results for an external shell wrapper.
//
// APPLICATION INTERFACES
//   NVM: Socket.IO ZWAVE_API / backupNVMRaw
//   Store: GET /api/store/backup
//   Health: GET /health/zwave
//
// SECURITY
//   Supply credentials at runtime; keep backup payloads private.
//   Use the local container endpoint; do not send credentials over
//   untrusted networks. Never commit credentials or backup archives.
//
// DESIGN BOUNDARIES
//   No additional software, MQTT or exposed ports required.
//   Scheduling, retention and complete Store snapshots are external.
//
// KNOWN LIMITATIONS
//   NVM extraction temporarily interrupts radio operation.
//   Store backup endpoint is undocumented; revalidate after upgrades.
//   Actual restoration remains untested.
//   Compatibility with other application versions is unverified.
//   HTTP authentication and Store requests have no explicit timeout.
//   Use the companion wrapper for scheduling and operational safeguards.
//
// VALIDATION — 2026-12-23
//   Node.js, Fetch, WebSocket and controller health endpoint: PASS
//   Authenticated NVM backup: PASS (40,960 bytes).
//   Authenticated Store backup: PASS (after one failed login; cause unknown).
//   Combined Store and NVM backup: PASS in companion wrapper.
//   Controller readiness and physical LED control after backup: PASS.
//   Actual restore: NOT TESTED.
//
// LICENSING AND ACKNOWLEDGEMENTS
//   Original backup client contributed by a family member,
//   who granted permission on 24 December 2026 to publish,
//   use, modify and redistribute the code under the MIT License.
//   Subsequent documentation, integration and operational validation
//   were undertaken as part of this project.
//   SPDX-License-Identifier: MIT
//   See the repository LICENSE file for licence terms.
//
// DEVELOPMENT REFERENCES
//   https://github.com/zwave-js/zwave-js-ui/blob/v11.28.1/docs/guide/socket-api.md
//   https://github.com/zwave-js/zwave-js-ui/blob/v11.28.1/docs/guide/healthcheck.md
//   https://github.com/zwave-js/zwave-js-ui/blob/v11.28.1/api/lib/ZwaveClient.ts
//   https://github.com/zwave-js/zwave-js-ui/blob/v11.28.1/api/app.ts
//
// REVISION HISTORY
//   R01 — Documented development baseline; original executable code unchanged.
//   R02 — Publication documentation, attribution and validation results;
//         executable code unchanged.
// =============================================================================

// Z-Wave JS UI backup client. Uses only what ships in the container's Node 24
// (global fetch + WebSocket). Run it with:
//   docker exec -i zwave-js-ui node --input-type=module - < zwave-backup.mjs
//
// Env: ZUI_URL       default http://127.0.0.1:8091
//      ZUI_USER, ZUI_PASS   only if authentication is enabled
//      ZUI_ACTION    all | ready | store | nvm            (default all)
//      READY_TIMEOUT seconds to wait for the driver       (default 300)
//      WAIT_NODES    1 = also wait for every node to finish its interview
//      NVM_TIMEOUT   seconds allowed for the NVM read     (default 900)
import { stat } from 'node:fs/promises'
import { join } from 'node:path'

const env = process.env
const URL_BASE = (env.ZUI_URL || 'http://127.0.0.1:8091').replace(/\/$/, '')
const ACTION = env.ZUI_ACTION || 'all'
const READY_TIMEOUT = Number(env.READY_TIMEOUT || 300) * 1000
const NVM_TIMEOUT = Number(env.NVM_TIMEOUT || 900) * 1000
const BACKUPS =
	env.BACKUPS_DIR ||
	join(env.STORE_DIR || '/usr/src/app/store', 'backups')

const sleep = (ms) => new Promise((r) => setTimeout(r, ms))
const log = (m) => console.error(`${new Date().toISOString()} ${m}`)

async function waitDriver() {
	const end = Date.now() + READY_TIMEOUT
	let last = 'no response'
	while (Date.now() < end) {
		try {
			// Every GET needs an explicit Accept header. With */* the web app's
			// history fallback takes the request and answers with the HTML page.
			const r = await fetch(`${URL_BASE}/health/zwave`, {
				headers: { Accept: 'text/plain' },
				signal: AbortSignal.timeout(5000),
			})
			const body = (await r.text()).trim()
			// Check the body too: the rate limiter answers 200 with a JSON error.
			if (r.status === 200 && body === 'Ok') return
			last = `HTTP ${r.status} ${body.slice(0, 80)}`
		} catch (e) {
			last = e.cause?.code || e.message
		}
		await sleep(5000)
	}
	throw new Error(`driver not ready in time (last: ${last})`)
}

async function login() {
	const r = await fetch(`${URL_BASE}/api/auth-enabled`, {
		headers: { Accept: 'application/json' },
	})
	if (!(await r.json()).data) return undefined
	if (!env.ZUI_USER || !env.ZUI_PASS)
		throw new Error('authentication is enabled: set ZUI_USER and ZUI_PASS')
	const a = await fetch(`${URL_BASE}/api/authenticate`, {
		method: 'POST',
		headers: {
			'Content-Type': 'application/json',
			Accept: 'application/json',
		},
		body: JSON.stringify({ username: env.ZUI_USER, password: env.ZUI_PASS }),
	})
	const j = await a.json()
	if (!j.success) throw new Error(`login failed: ${j.message}`)
	return j.user.token
}

async function storeBackup(token) {
	const r = await fetch(`${URL_BASE}/api/store/backup`, {
		headers: {
			Accept: 'application/zip, application/json',
			...(token && { Authorization: `Bearer ${token}` }),
		},
	})
	const type = r.headers.get('content-type') || ''
	// Auth and rate-limit errors are also HTTP 200, but JSON
	if (!r.ok || !type.includes('application/zip'))
		throw new Error(`store backup: HTTP ${r.status} ${await r.text()}`)
	const name = /filename="([^"]+)"/.exec(
		r.headers.get('content-disposition') || '',
	)?.[1]
	const buf = Buffer.from(await r.arrayBuffer())
	if (buf.length < 22 || buf.readUInt32LE(0) !== 0x04034b50)
		throw new Error('store backup: response is not a ZIP')
	const file = join(BACKUPS, 'store', name)
	if ((await stat(file)).size !== buf.length)
		throw new Error('store backup: size on disk differs from download')
	return { file, bytes: buf.length }
}

// Minimal Socket.IO v4 client: one connection, one event with acknowledgement
function call(token, event, payload, timeout) {
	return new Promise((resolve, reject) => {
		const ws = new WebSocket(
			`${URL_BASE.replace(/^http/, 'ws')}/socket.io/?EIO=4&transport=websocket`,
		)
		let done = false
		const finish = (err, val) => {
			if (done) return
			done = true
			clearTimeout(timer)
			ws.close()
			err ? reject(err) : resolve(val)
		}
		const timer = setTimeout(
			() => finish(new Error(`${event}: timed out`)),
			timeout,
		)
		ws.onerror = () => finish(new Error(`${event}: socket error`))
		ws.onclose = () => finish(new Error(`${event}: socket closed early`))
		ws.onmessage = ({ data }) => {
			if (typeof data !== 'string') return // binary attachment (the NVM bytes)
			if (data[0] === '0') ws.send('40' + (token ? JSON.stringify({ token }) : ''))
			else if (data[0] === '2') ws.send('3')
			else if (data.startsWith('44'))
				finish(new Error(`${event}: rejected ${data.slice(2)}`))
			else if (data.startsWith('40'))
				ws.send('421' + JSON.stringify([event, payload]))
			else {
				// 43 = ack, 46<n>- = ack with n binary attachments; our ack id is 1
				const m = /^4(?:3|6\d+-)1(\[.*)$/s.exec(data)
				if (m) finish(null, JSON.parse(m[1])[0])
			}
		}
	})
}

async function waitNodes(token) {
	const end = Date.now() + READY_TIMEOUT
	while (Date.now() < end) {
		const s = await call(token, 'INITED', true, 30000)
		if (s.info?.status === 'scan done') return
		log(`waiting for nodes, status: ${s.info?.status}`)
		await sleep(10000)
	}
	throw new Error('driver is ready, but not all nodes finished in time')
}

async function nvmBackup(token) {
	const r = await call(
		token,
		'ZWAVE_API',
		{ api: 'backupNVMRaw', args: [] },
		NVM_TIMEOUT,
	)
	if (!r.success) throw new Error(`NVM backup: ${r.message}`)
	const file = join(BACKUPS, 'nvm', `${r.result.fileName}.bin`)
	const { size } = await stat(file)
	if (!size) throw new Error('NVM backup: file is empty')
	return { file, bytes: size }
}

try {
	const out = {}
	await waitDriver()
	log('driver ready')
	const token = await login()
	if (env.WAIT_NODES === '1') await waitNodes(token)
	if (ACTION === 'all' || ACTION === 'store') out.store = await storeBackup(token)
	if (ACTION === 'all' || ACTION === 'nvm') {
		out.nvm = await nvmBackup(token)
		await waitDriver() // the radio is off during the read: confirm it came back
	}
	console.log(JSON.stringify({ ok: true, ...out }))
	process.exit(0)
} catch (e) {
	log(`FAILED: ${e.message}`)
	process.exit(1)
}

