'use strict';
'require view';
'require form';
'require uci';
'require rpc';
'require ui';
'require poll';

var pinginfo = _('Used only to verify if Internet access is available (simple ping)');

var callWhStatus = rpc.declare({
	object: 'warp-healer',
	method: 'status',
	expect: {}
});

var callWhLog = rpc.declare({
	object: 'warp-healer',
	method: 'log',
	expect: { 'log': '' }
});

var callWhIfaces = rpc.declare({
	object: 'warp-healer',
	method: 'ifaces',
	expect: { 'interfaces': [] }
});

var callWhAction = rpc.declare({
	object: 'warp-healer',
	method: 'action',
	params: [ 'op', 'iface', 'endpoint' ],
	expect: {}
});

return view.extend({
	appVersion: '1.1.18',
	pendingOps: {},
	_notifiedUpdateVer: '',
	ifaceProtoMap: {},
	pollInFlight: false,
	lastStatus: null,
	lastLog: '',
	lastBusyKey: '',

	txt: function (s) {
		return document.createTextNode(s == null ? '' : String(s));
	},

	load: function () {
		var self = this;
		return Promise.all([
			uci.load('warp-healer'),
			callWhIfaces().catch(function () { return []; }),
			callWhStatus().catch(function () { return null; }),
			callWhLog().catch(function () { return ''; })
		]).then(function (res) {
			var map = {};
			var list = Array.isArray(res[1]) ? res[1] : [];
			for (var i = 0; i < list.length; i++) {
				if (list[i] && list[i].iface)
					map[list[i].iface] = list[i].proto || '';
			}
			self.ifaceProtoMap = map;
			return res;
		});
	},

	isNewerVersion: function (latest, current) {
		if (!latest || !current)
			return false;
		var a = String(latest).replace(/^v/i, '').split(/[-+]/)[0].split('.').map(function (n) { return parseInt(n, 10) || 0; });
		var b = String(current).replace(/^v/i, '').split(/[-+]/)[0].split('.').map(function (n) { return parseInt(n, 10) || 0; });
		var len = Math.max(a.length, b.length);
		for (var i = 0; i < len; i++) {
			var av = i < a.length ? a[i] : 0;
			var bv = i < b.length ? b[i] : 0;
			if (av > bv)
				return true;
			if (av < bv)
				return false;
		}
		return false;
	},

	renderHeaderBadges: function (statusData) {
		var data = (statusData && typeof statusData === 'object') ? statusData : {};
		if (typeof statusData === 'string') {
			try { data = JSON.parse(statusData); } catch (e) {}
		}
		var curVer = (data && data.version) ? String(data.version) : this.appVersion;
		return [
			E('span', {
				'style': 'font-size:.85em;font-weight:600;padding:2px 8px;border-radius:4px;border:1px solid var(--border-color-medium,rgba(128,128,128,.35));background:var(--background-color-medium,transparent);color:var(--text-color-high,inherit);vertical-align:middle;'
			}, this.txt('v' + curVer.replace(/^v/i, '')))
		];
	},

	notifyUpdateIfNeeded: function (statusData) {
		var data = (statusData && typeof statusData === 'object') ? statusData : {};
		if (typeof statusData === 'string') {
			try { data = JSON.parse(statusData); } catch (e) {}
		}
		var curVer = (data && data.version) ? String(data.version) : this.appVersion;
		var latestVer = (data && data.latest_version) ? String(data.latest_version) : '';
		if (!this.isNewerVersion(latestVer, curVer))
			return;
		var cleanLatest = latestVer.replace(/^v/i, '');
		if (this._notifiedUpdateVer === cleanLatest)
			return;
		this._notifiedUpdateVer = cleanLatest;
		ui.addNotification(null, E('p', { 'style': 'display:flex;align-items:center;gap:10px;flex-wrap:wrap;' }, [
			E('span', {}, this.txt(_('Update available: v%s').format(cleanLatest))),
			E('a', {
				'class': 'cbi-button cbi-button-action',
				'style': 'text-decoration:none;',
				'href': 'https://github.com/WIN4ig/WARP-Healer/releases/latest',
				'target': '_blank',
				'rel': 'noopener noreferrer'
			}, _('Open latest release on GitHub'))
		]), 'notice');
	},

	// one human age format for every "N ago" in the card; 0 is a real age ("0s ago"), not "no data"
	fmtAge: function (secs) {
		secs = Math.max(0, Math.round(Number(secs) || 0));
		if (secs < 60)
			return _('%ss ago').format(secs);
		if (secs < 3600)
			return _('%smin ago').format(Math.floor(secs / 60));
		return _('%sh ago').format(Math.floor(secs / 3600));
	},

	translateStatusMsg: function (msg) {
		if (!msg)
			return '';

		// trailing markers added by the script: "... (check: ntc.party)" and "... (runtime only)"
		var chkFail = '';
		var mc = msg.match(/^(.*) \(check: ([^)]+)\)$/);
		if (mc) {
			msg = mc[1];
			chkFail = mc[2];
		}

		var rtOnly = false;
		if (msg.slice(-15) === ' (runtime only)') {
			rtOnly = true;
			msg = msg.slice(0, -15);
		}

		var map = {
			'All checks OK': _('All checks OK'),
			'Switched & verified OK': _('Switched & verified OK'),
			'Searching working endpoint': _('Searching working endpoint'),
			'Stage 1: searching working AWG profile': _('Stage 1: searching working AWG profile'),
			'Stage 2: optimizing AWG profile': _('Stage 2: optimizing AWG profile'),
			'Stage 2: confirming the tuned profile': _('Stage 2: confirming the tuned profile'),
			'AWG profile active': _('AWG profile active'),
			'AWG profile active (rollback)': _('AWG profile active (rollback)'),
			'AWG profile active (polish reverted)': _('AWG profile active (polish reverted)'),
			'Current profile kept': _('Current profile kept'),
			'Initial AWG restored': _('Initial AWG restored'),
			'Last verified state restored': _('Last verified state restored'),
			'Checks recovered on retry': _('Checks recovered on retry'),
			'Checks fail on this path; tunnel kept': _('Checks fail on this path; tunnel kept'),
			'AWG autotune failed': _('AWG autotune failed'),
			'Autotune failed; only basic traffic works': _('Autotune failed; only basic traffic works'),
			'Cannot initialize probe interface': _('Cannot initialize probe interface'),
			'Cannot register WARP probe account': _('Cannot register WARP probe account'),
			'No checks configured': _('No checks configured'),
			'Not a WireGuard/AmneziaWG interface': _('Not a WireGuard/AmneziaWG interface'),
			'Not a Cloudflare WARP interface': _('Not a Cloudflare WARP interface'),
			'Kept basic working tunnel (no strict match)': _('Kept basic working tunnel (no strict match)'),
			'Fallback tunnel active (seeking strict match)': _('Fallback tunnel active (seeking strict match)'),
			'No working WARP endpoint found': _('No working WARP endpoint found'),
			'No other node found; kept current': _('No other node found; kept current'),
			'Cannot determine current node; kept current': _('Cannot determine current node; kept current'),
			'Cannot determine current node': _('Cannot determine current node'),
			'Manual endpoint switch failed; kept current': _('Manual endpoint switch failed; kept current'),
			'Manual endpoint switch failed': _('Manual endpoint switch failed'),
			'Hourly switch limit reached; kept current': _('Hourly switch limit reached; kept current'),
			'Manual selection grace active': _('Manual selection grace active'),
			'Interface starting (handshake grace)': _('Interface starting (handshake grace)'),
			'Recovered via local UDP port rebind': _('Recovered via local UDP port rebind'),
			'Base Internet unavailable': _('Base Internet unavailable')
		};
		var hasOwn = Object.prototype.hasOwnProperty;
		var res = hasOwn.call(map, msg) ? map[msg] : msg;
		if (!hasOwn.call(map, msg)) {
			var mp = msg.match(/^Best partial match active \(([^)]+) checks\)$/);
			if (mp)
				res = _('Best partial match active (%s checks)').format(mp[1]);
			else {
				var mk = msg.match(/^Best partial match kept \(([^)]+) checks\)$/);
				if (mk)
					res = _('Best partial match kept (%s checks)').format(mk[1]);
			}
		}

		if (chkFail)
			res = _('%s (failed check: %s)').format(res, chkFail);
		if (rtOnly)
			res = _('%s (runtime only)').format(res);

		return res;
	},

	refreshStatusBox: function (force) {
		var self = this;
		if (!force && self.pollInFlight)
			return Promise.resolve();
		self.pollSeq = (self.pollSeq || 0) + 1;
		var mySeq = self.pollSeq;
		self.pollInFlight = true;
		return Promise.all([
			callWhStatus().catch(function () { return undefined; }),
			callWhLog().catch(function () { return undefined; })
		]).then(function (res) {
			if (mySeq !== self.pollSeq)
				return;
			self.pollInFlight = false;
			var statusObj = (res[0] !== undefined) ? res[0] : self.lastStatus;
			var logText = (res[1] !== undefined) ? res[1] : self.lastLog;
			var parsed = (statusObj && typeof statusObj === 'object') ? statusObj : null;
			var items = [];
			if (parsed) {
				items = Array.isArray(parsed.interfaces) ? parsed.interfaces : (parsed.iface ? [parsed] : []);
			}

			var nowMs = Date.now();
			var opKeys = Object.keys(self.pendingOps);
			for (var k = 0; k < opKeys.length; k++) {
				var opIf = opKeys[k];
				var op = self.pendingOps[opIf];
				var opAge = nowMs - op.startedAt;
				var maxWait = (op.action === 'autotune' || op.action === 'switch' || op.action === 'switch_node') ? 600000 : ((op.action === 'use_ep' || op.action === 'restore') ? 180000 : 120000);
				var matchedItem = null;
				for (var i = 0; i < items.length; i++) {
					if (items[i].iface === opIf) {
						matchedItem = items[i];
						break;
					}
				}
				if (matchedItem) {
					var it = matchedItem;
					if (it.state === 'searching' || it.state === 'autotune') {
						op.seenActive = true;
						continue;
					}
					var curEpoch = Number(it.updated_epoch || 0);
					var curMsg = it.message || '';
					var changed = (curEpoch > op.baseEpoch) || (curEpoch === op.baseEpoch && curMsg !== (op.baseMsg || ''));
					if (op.seenActive || (changed && opAge > 1200)) {
						delete self.pendingOps[opIf];
						var epLabel = (it.endpoint || '—') + (it.colo ? ' (' + it.colo + ')' : '');
						var loc = self.translateStatusMsg(curMsg);
						var rawMsg = curMsg;
						if (op.action === 'switch_node') {
							if (it.state === 'error' ||
							    rawMsg.indexOf('No other node found; kept current') === 0 ||
							    rawMsg.indexOf('Cannot determine current node') === 0) {
								ui.addNotification(null, E('p', self.txt(_('%s: another node was not found (%s).').format(opIf, loc))), 'warning');
							} else if (it.state === 'fallback') {
								ui.addNotification(null, E('p', self.txt(_('%s: switched to reserve node %s (%s).').format(opIf, epLabel, loc))), 'warning');
							} else {
								ui.addNotification(null, E('p', self.txt(_('%s: switched node to %s.').format(opIf, epLabel))), 'info');
							}
						} else if (op.action === 'switch') {
							if (rawMsg.indexOf('Best partial match active') === 0) {
								ui.addNotification(null, E('p', self.txt(_('%s: switched to reserve endpoint %s (%s).').format(opIf, epLabel, loc))), 'info');
							} else if (it.state === 'error' ||
							    rawMsg.indexOf('Manual endpoint switch failed') === 0 ||
							    rawMsg.indexOf('No working WARP endpoint found') === 0 ||
							    rawMsg.indexOf('Kept basic working tunnel (no strict match)') === 0 ||
							    rawMsg.indexOf('Best partial match kept') === 0 ||
							    rawMsg.indexOf('Checks fail on this path; tunnel kept') === 0) {
								ui.addNotification(null, E('p', self.txt(_('%s: no better endpoint found (%s).').format(opIf, loc))), 'warning');
							} else if (it.state === 'fallback') {
								ui.addNotification(null, E('p', self.txt(_('%s: switched to reserve endpoint %s (%s).').format(opIf, epLabel, loc))), 'warning');
							} else {
								ui.addNotification(null, E('p', self.txt(_('%s: switched endpoint to %s.').format(opIf, epLabel))), 'info');
							}
						} else if (op.action === 'use_ep') {
							if (it.state === 'error' || rawMsg.indexOf('Manual endpoint switch failed') === 0) {
								ui.addNotification(null, E('p', self.txt(_('%s: no better endpoint found (%s).').format(opIf, loc))), 'warning');
							} else if (it.state === 'fallback') {
								ui.addNotification(null, E('p', self.txt(_('%s: switched to reserve endpoint %s (%s).').format(opIf, epLabel, loc))), 'warning');
							} else {
								ui.addNotification(null, E('p', self.txt(_('%s: switched endpoint to %s.').format(opIf, epLabel))), 'info');
							}
						} else if (op.action === 'restore') {
							if (it.state === 'ok') {
								ui.addNotification(null, E('p', self.txt(_('%s: all checks passed (%s).').format(opIf, epLabel))), 'info');
							} else {
								ui.addNotification(null, E('p', self.txt(_('%s: check finished with warning (%s).').format(opIf, loc))), 'warning');
							}
						} else if (op.action === 'autotune') {
							if (it.state === 'ok') {
								if (it.message === 'Current profile kept' || it.message === 'Last verified state restored') {
									ui.addNotification(null, E('p', self.txt(opIf + ': ' + loc + '.')), 'info');
								} else {
									ui.addNotification(null, E('p', self.txt(_('%s: AWG parameters tuned (%s).').format(opIf, it.awg || loc))), 'info');
								}
							} else {
								ui.addNotification(null, E('p', self.txt(_('%s: AWG autotune finished without strict pass (%s).').format(opIf, loc))), 'warning');
							}
						} else if (op.action === 'trigger') {
							if (it.state === 'ok') {
								ui.addNotification(null, E('p', self.txt(_('%s: all checks passed (%s).').format(opIf, epLabel))), 'info');
							} else {
								ui.addNotification(null, E('p', self.txt(_('%s: check finished with warning (%s).').format(opIf, loc))), 'warning');
							}
						}
						continue;
					}
				}
				if (opAge > maxWait) {
					delete self.pendingOps[opIf];
				}
			}

			var statusSig = statusObj ? JSON.stringify(statusObj) : '';
			var busyKey = Object.keys(self.pendingOps).sort().map(function (n) {
				return n + ':' + self.pendingOps[n].action;
			}).join(',');
			var prevSig = self.lastStatus ? JSON.stringify(self.lastStatus) : '';
			if (!force && statusSig === prevSig && logText === self.lastLog && busyKey === self.lastBusyKey)
				return;

			self.lastStatus = statusObj;
			self.lastLog = logText;
			self.lastBusyKey = busyKey;

			self.notifyUpdateIfNeeded(statusObj);

			var hb = document.getElementById('warp-healer-header-badges');
			if (hb) {
				var newBadges = self.renderHeaderBadges(statusObj);
				while (hb.firstChild)
					hb.removeChild(hb.firstChild);
				for (var b = 0; b < newBadges.length; b++)
					hb.appendChild(newBadges[b]);
			}

			var cur = document.getElementById('warp-healer-status-box');
			if (cur && cur.parentNode) {
				var openMap = {};
				var oldDets = cur.querySelectorAll('details[data-det-id]');
				for (var d = 0; d < oldDets.length; d++) {
					if (oldDets[d].open)
						openMap[oldDets[d].getAttribute('data-det-id')] = true;
				}
				var logOpen = !!openMap['__log__'];
				var oldPre = logOpen ? cur.querySelector('details[data-det-id="__log__"] pre') : null;
				var prevScrollTop = oldPre ? oldPre.scrollTop : 0;
				var wasAtBottom = oldPre ? (oldPre.scrollTop + oldPre.clientHeight >= oldPre.scrollHeight - 16) : false;

				var fresh = self.renderStatusBox(statusObj, logText);
				var newDets = fresh.querySelectorAll('details[data-det-id]');
				for (var d2 = 0; d2 < newDets.length; d2++) {
					if (openMap[newDets[d2].getAttribute('data-det-id')])
						newDets[d2].open = true;
				}

				cur.parentNode.replaceChild(fresh, cur);

				if (logOpen) {
					var newPre = fresh.querySelector('details[data-det-id="__log__"] pre');
					if (newPre)
						newPre.scrollTop = wasAtBottom ? newPre.scrollHeight : prevScrollTop;
				}
			}
		}).catch(function () {
			if (mySeq === self.pollSeq)
				self.pollInFlight = false;
		});
	},

	execAction: function (op, iface, endpoint, msg, actionTag) {
		var self = this;
		if (actionTag && iface) {
			var baseEpoch = 0;
			var baseMsg = '';
			var curData = self.lastStatus;
			if (curData && typeof curData === 'object') {
				var curList = Array.isArray(curData.interfaces) ? curData.interfaces : (curData.iface ? [curData] : []);
				for (var i = 0; i < curList.length; i++) {
					if (curList[i].iface === iface) {
						baseEpoch = Number(curList[i].updated_epoch || 0);
						baseMsg = curList[i].message || '';
						break;
					}
				}
			}
			self.pendingOps[iface] = {
				action: actionTag,
				startedAt: Date.now(),
				baseEpoch: baseEpoch,
				baseMsg: baseMsg,
				seenActive: false
			};
		}

		return callWhAction(op, iface || '', endpoint || '').then(function (res) {
			var ok = !res || res.ok !== false;
			if (!ok) {
				if (actionTag && iface)
					delete self.pendingOps[iface];
				self.refreshStatusBox(true);
				var why = (res && res.error) ? String(res.error) : ('exit ' + ((res && res.code != null) ? res.code : 1));
				ui.addNotification(null, E('p', self.txt(_('Execution error: %s').format(why))), 'error');
				return;
			}
			if (msg)
				ui.addNotification(null, E('p', self.txt(msg)), 'info');
			self.refreshStatusBox(true);
			window.setTimeout(function () { self.refreshStatusBox(false); }, 700);
			window.setTimeout(function () { self.refreshStatusBox(false); }, 1800);
		}).catch(function (err) {
			if (actionTag && iface)
				delete self.pendingOps[iface];
			self.refreshStatusBox(true);
			ui.addNotification(null, E('p', self.txt(_('Execution error: %s').format(err.message))), 'error');
		});
	},

	renderStatusBox: function (statusData, rawLog) {
		var self = this;
		var data = (statusData && typeof statusData === 'object') ? statusData : {};
		if (typeof statusData === 'string') {
			try { data = JSON.parse(statusData); } catch (e) {}
		}

		var list = Array.isArray(data.interfaces) ? data.interfaces : [];
		if (!list.length && data.iface) list = [data];

		var stateMap = {
			'ok': { text: _('Working'), color: '#2b8a3e' },
			'fallback': { text: _('Reserve WARP'), color: '#0284c7' },
			'starting': { text: _('Starting...'), color: '#0284c7' },
			'searching': { text: _('Searching endpoint...'), color: '#d97706' },
			'autotune': { text: _('Tuning AWG...'), color: '#1d4ed8' },
			'no_inet': { text: _('No base Internet'), color: '#dc2626' },
			'error': { text: _('Error / unavailable'), color: '#dc2626' }
		};

		var hasOwn = Object.prototype.hasOwnProperty;
		var cards = list.length ? list.map(function (s) {
			var st = hasOwn.call(stateMap, s.state) ? stateMap[s.state] : { text: s.state || _('Waiting...'), color: '#6b7280' };
			// Number() maps '' / undefined / 0 to a non-positive value, so a fresh reading shows no age
			var spdAge = '';
			var spdSecs = Number(s.speed_age_s);
			if (spdSecs > 0)
				spdAge = ' (' + self.fmtAge(spdSecs) + ')';
			var spd = (s.speed_kbps && Number(s.speed_kbps) > 0)
				? (Number(s.speed_kbps) / 1000).toFixed(1) + ' ' + _('Mbps') + spdAge
				: '—';
			var rtt = s.rtt_ms ? s.rtt_ms + ' ' + _('ms') : '—';
			var hs = (s.handshake_age_s !== '' && s.handshake_age_s !== undefined)
				? self.fmtAge(s.handshake_age_s)
				: '—';
			var pendingThis = self.pendingOps[s.iface] || null;
			var isBusy = (s.state === 'searching' || s.state === 'autotune' || !!pendingThis);
			var activeAction = pendingThis ? pendingThis.action : (s.state === 'autotune' ? 'autotune' : (s.state === 'searching' ? 'switch' : ''));
			var ifProto = self.ifaceProtoMap[s.iface] || '';
			var isAwg = (ifProto === 'amneziawg');

			var btnCheckLabel = (activeAction === 'trigger') ? _('Testing...') : _('Test tunnel');
			var btnSwitchLabel = (activeAction === 'switch') ? _('Switching...') : _('Switch endpoint');
			var btnSwitchNodeLabel = (activeAction === 'switch_node') ? _('Switching node...') : _('Switch node');
			var btnTuneLabel = (activeAction === 'autotune') ? _('Tuning AWG params...') : _('Tune AWG params');
			var btnRestoreLabel = (activeAction === 'restore') ? _('Restoring params...') : _('Restore AWG params');

			var btns = [
				E('button', {
					'class': 'cbi-button cbi-button-action',
					'title': _('Run strict tunnel checks, latency/loss/speed test, and switch only on failure'),
					'disabled': isBusy ? 'disabled' : null,
					'click': ui.createHandlerFn(self, function () {
						return self.execAction(
							'trigger', s.iface, '',
							_('Check started for %s.').format(s.iface),
							'trigger'
						);
					})
				}, btnCheckLabel),
				E('button', {
					'class': 'cbi-button cbi-button-apply',
					'disabled': isBusy ? 'disabled' : null,
					'click': ui.createHandlerFn(self, function () {
						return self.execAction(
							'force-switch', s.iface, '',
							_('Searching new endpoint for %s.').format(s.iface),
							'switch'
						);
					})
				}, btnSwitchLabel),
				E('button', {
					'class': 'cbi-button cbi-button-apply',
					'disabled': isBusy ? 'disabled' : null,
					'click': ui.createHandlerFn(self, function () {
						return self.execAction(
							'force-switch-node', s.iface, '',
							_('Searching another node for %s.').format(s.iface),
							'switch_node'
						);
					})
				}, btnSwitchNodeLabel),
				E('button', {
					'class': 'cbi-button cbi-button-neutral',
					'title': isAwg
						? _('Run 2-stage search for WARP-compatible AWG parameters')
						: _('Available only for AmneziaWG interfaces'),
					'disabled': (isBusy || !isAwg) ? 'disabled' : null,
					'click': ui.createHandlerFn(self, function () {
						return self.execAction(
							'force-autotune', s.iface, '',
							_('Started 2-stage AWG parameter tuning for %s.').format(s.iface),
							'autotune'
						);
					})
				}, btnTuneLabel)
			];

			if (s.has_backup) {
				btns.push(E('button', {
					'class': 'cbi-button cbi-button-reset',
					'disabled': isBusy ? 'disabled' : null,
					'click': ui.createHandlerFn(self, function () {
						return self.execAction(
							'restore-awg', s.iface, '',
							_('Restoring initial AWG profile for %s.').format(s.iface),
							'restore'
						);
					})
				}, btnRestoreLabel));
			}

			var locMsg = self.translateStatusMsg(s.message);
			var poolList = Array.isArray(s.pool) ? s.pool : [];
			var probeList = Array.isArray(s.probes) ? s.probes : [];

			var verdictMap = {
				'no_hs': _('No handshake'),
				'node_reject': _('Node rejected'),
				'check_fail': _('Check failed'),
				'ok': _('Passed'),
				'ecmp_fail': _('Live verify failed')
			};

			var rttLoss = rtt + ((s.rtt_ms && s.loss_pct !== '' && s.loss_pct !== undefined) ? ' (' + s.loss_pct + '%)' : '');

			var awgTitle = isAwg
				? _('AmneziaWG profile parameters')
				: _('Standard WireGuard (no AmneziaWG obfuscation)');
			if (s.awg) {
				var awgHints = [ _('Jc: junk packet count'), _('J: junk size min-max') ];
				if (/\bI[2-5]=/.test(s.awg))
					awgHints.push(_('I1-I5: init signature bytes'));
				else if (/\bI1=/.test(s.awg))
					awgHints.push(_('I1: init signature bytes'));
				if (/\bPad=/.test(s.awg))
					awgHints.push(_('Pad: random content padding (bytes)'));
				if (/\bRT=/.test(s.awg))
					awgHints.push(_('RT: random trailers'));
				awgTitle = awgHints.join(', ');
			}

			// dom.append() turns null array entries into a literal "null" text node, so build the list conditionally
			var statusNodes = [
				E('div', { 'style': 'font-size:.85em;opacity:.7;' }, _('Interface / Status')),
				E('strong', { 'style': 'color:' + st.color }, self.txt((s.iface || '—') + ': ' + st.text))
			];

			var cardNodes = [
				E('div', { 'style': 'display:grid;grid-template-columns:repeat(auto-fit,minmax(165px,1fr));gap:10px;' }, [
					E('div', {}, statusNodes),
					E('div', {}, [
						E('div', { 'style': 'font-size:.85em;opacity:.7;' }, _('Endpoint / Node')),
						E('strong', {}, self.txt((s.endpoint || '—') + (s.colo ? ' (' + s.colo + ')' : '')))
					]),
					E('div', { 'title': _('Average ping RTT, packet loss % and throughput') }, [
						E('div', { 'style': 'font-size:.85em;opacity:.7;' }, _('RTT / Loss / Speed')),
						E('strong', {}, self.txt(rttLoss + ' / ' + spd))
					]),
					E('div', { 'title': _('Endpoint switches in the last 24 hours and when the last one happened') }, [
						E('div', { 'style': 'font-size:.85em;opacity:.7;' }, _('Switches (24 h)')),
						E('strong', {}, self.txt(String(s.switches_24h || 0) +
							(s.last_switch_ts
								? ' · ' + self.fmtAge(Math.max(0, Math.round((Number(s.updated_epoch || data.updated_epoch || 0) || Math.round(Date.now() / 1000)) - s.last_switch_ts)))
								: '')))
					]),
					E('div', { 'title': _('Time since last WireGuard/AmneziaWG handshake') }, [
						E('div', { 'style': 'font-size:.85em;opacity:.7;' }, _('Handshake')),
						E('strong', {}, self.txt(hs))
					]),
					E('div', { 'title': awgTitle }, [
						E('div', { 'style': 'font-size:.85em;opacity:.7;' }, _('AWG profile')),
						E('strong', {}, self.txt(s.awg || '—'))
					]),
					E('div', {}, [
						E('div', { 'style': 'font-size:.85em;opacity:.7;' }, _('Updated')),
						E('span', {}, self.txt((s.updated || '—') + (locMsg ? ' — ' + locMsg : '')))
					])
				]),
				E('div', { 'style': 'margin-top:10px;display:flex;gap:8px;flex-wrap:wrap;' }, btns)
			];

			if (poolList.length || probeList.length) {
				var detGrid = [];
				if (poolList.length) {
					detGrid.push(E('div', {}, [
						E('div', { 'style': 'font-size:.85em;font-weight:600;margin-bottom:4px;opacity:.8;' }, _('Saved pool (RAM)')),
						E('table', { 'class': 'table', 'style': 'margin:0;' }, [
							E('tr', { 'class': 'tr table-titles' }, [
								E('th', { 'class': 'th' }, _('Endpoint')),
								E('th', { 'class': 'th' }, _('Node')),
								E('th', { 'class': 'th' }, _('RTT')),
								E('th', { 'class': 'th' }, _('Loss')),
								E('th', { 'class': 'th right' }, _('Actions'))
							])
						].concat(poolList.map(function (item) {
							var isCurrent = (item.ep === s.endpoint);
							var pRtt = (item.rtt_ms && item.rtt_ms !== '999') ? (item.rtt_ms + ' ' + _('ms')) : '—';
							var pLossNum = (item.loss_pct !== '' && item.loss_pct !== undefined) ? Number(item.loss_pct) : 0;
							var pLoss = isNaN(pLossNum) ? '0%' : (pLossNum + '%');
							var rowBtns = [];
							if (isCurrent) {
								rowBtns.push(E('span', { 'style': 'font-size:.85em;opacity:.7;margin-right:4px;' }, _('active')));
							} else {
								rowBtns.push(E('button', {
									'class': 'cbi-button cbi-button-action',
									'style': 'padding:2px 8px;font-size:.85em;margin-right:4px;',
									'disabled': isBusy ? 'disabled' : null,
									'click': ui.createHandlerFn(self, function () {
										return self.execAction(
											'use-endpoint', s.iface, item.ep,
											_('Switching %s to %s.').format(s.iface, item.ep),
											'use_ep'
										);
									})
								}, _('Use')));
							}
							rowBtns.push(E('button', {
								'class': 'cbi-button cbi-button-reset',
								'style': 'padding:2px 7px;font-size:.85em;',
								'title': _('Remove from pool'),
								'disabled': isBusy ? 'disabled' : null,
								'click': ui.createHandlerFn(self, function () {
									return self.execAction(
										'drop-endpoint', s.iface, item.ep,
										_('Removed %s from pool.').format(item.ep),
										null
									);
								})
							}, '×'));
							return E('tr', { 'class': 'tr' }, [
								E('td', { 'class': 'td' }, self.txt(item.ep || '—')),
								E('td', { 'class': 'td' }, self.txt(item.colo || '—')),
								E('td', { 'class': 'td' }, self.txt(pRtt)),
								E('td', { 'class': 'td', 'style': pLossNum > 0 ? 'color:#d97706;font-weight:600;' : null }, self.txt(pLoss)),
								E('td', { 'class': 'td right', 'style': 'white-space:nowrap;' }, rowBtns)
							]);
						})))
					]));
				}
				if (probeList.length) {
					detGrid.push(E('div', {}, [
						E('div', { 'style': 'font-size:.85em;font-weight:600;margin-bottom:4px;opacity:.8;' }, _('Last scan attempts')),
						E('table', { 'class': 'table', 'style': 'margin:0;' }, [
							E('tr', { 'class': 'tr table-titles' }, [
								E('th', { 'class': 'th' }, _('Endpoint')),
								E('th', { 'class': 'th' }, _('Node')),
								E('th', { 'class': 'th' }, _('Result')),
								E('th', { 'class': 'th' }, _('RTT')),
								E('th', { 'class': 'th' }, _('Loss'))
							])
						].concat(probeList.map(function (item) {
							var prRtt = (item.rtt_ms && item.rtt_ms !== '999') ? (item.rtt_ms + ' ' + _('ms')) : '—';
							var prLoss = (item.loss_pct !== '' && item.loss_pct !== undefined) ? (item.loss_pct + '%') : '—';
							var vText = hasOwn.call(verdictMap, item.verdict) ? verdictMap[item.verdict] : (item.verdict || '—');
							return E('tr', { 'class': 'tr' }, [
								E('td', { 'class': 'td' }, self.txt(item.ep || '—')),
								E('td', { 'class': 'td' }, self.txt(item.colo || '—')),
								E('td', { 'class': 'td' }, self.txt(vText)),
								E('td', { 'class': 'td' }, self.txt(prRtt)),
								E('td', { 'class': 'td' }, self.txt(prLoss))
							]);
						})))
					]));
				}
				cardNodes.push(E('details', { 'data-det-id': 'iface:' + (s.iface || ''), 'style': 'margin-top:8px;' }, [
					E('summary', { 'style': 'cursor:pointer;opacity:.85;' },
						_('Endpoint pool (%d) & last scan (%d)').format(poolList.length, probeList.length)),
					E('div', { 'style': 'margin-top:6px;display:grid;grid-template-columns:repeat(auto-fit,minmax(280px,1fr));gap:10px;' }, detGrid)
				]));
			}

			return E('div', { 'style': 'margin-bottom:12px;padding:12px;background:var(--background-color-low,#f8f9fa);border:1px solid var(--border-color-medium,#ddd);border-radius:6px;' }, cardNodes);
		}) : [
			E('div', { 'style': 'margin-bottom:12px;padding:10px;border:1px solid var(--border-color-medium,#ddd);border-radius:6px;' }, [
				E('span', {}, _('No WARP interfaces configured yet')),
				E('button', {
					'class': 'cbi-button cbi-button-action',
					'style': 'margin-left:10px;',
					'click': ui.createHandlerFn(self, function () {
						return self.execAction('trigger', '', '', _('WARP check started.'), null);
					})
				}, _('Test tunnel'))
			])
		];

		var logBlock = E('details', { 'data-det-id': '__log__', 'style': 'margin-top:6px;' }, [
			E('summary', { 'style': 'cursor:pointer;opacity:.85;' }, _('Recent events (service log)')),
			E('div', { 'style': 'margin-top:6px;display:flex;justify-content:space-between;align-items:center;gap:8px;' }, [
				E('span', { 'style': 'font-size:.85em;opacity:.7;' }, _('Auto-refresh: every 5s')),
				E('button', {
					'class': 'cbi-button cbi-button-neutral',
					'style': 'padding:2px 8px;font-size:.85em;',
					'click': ui.createHandlerFn(self, function () {
						return self.execAction('clear-log', '', '', _('Service log cleared.'), null);
					})
				}, _('Clear log'))
			]),
			E('pre', { 'style': 'margin-top:6px;max-height:220px;overflow-y:auto;white-space:pre-wrap;word-break:break-word;font-family:inherit;font-size:.85em;line-height:1.35;padding:8px;background:var(--background-color-medium,#eee);border-radius:4px;' }, self.txt(rawLog || _('Log is empty yet.')))
		]);

		return E('div', { 'class': 'cbi-section', 'id': 'warp-healer-status-box', 'style': 'margin-bottom:16px;' }, [
			E('h3', {}, _('Current WARP Status')),
			E('div', {}, cards),
			logBlock
		]);
	},

	render: function (data) {
		var conf = 'warp-healer';
		var m, s, o;
		var self = this;

		m = new form.Map(conf);

		s = m.section(form.TypedSection, 'warp-healer', _('General Settings'));
		s.anonymous = true;

		o = s.option(form.Flag, 'enabled', _('Service Enabled'));
		o.default = '1';
		o.rmempty = false;

		o = s.option(form.ListValue, 'timeout', _('Check launch interval'));
		o.default = '120';
		o.rmempty = false;
		o.value('60', _('1 minute'));
		o.value('120', _('2 minutes'));
		o.value('300', _('5 minutes'));
		o.value('600', _('10 minutes'));
		o.value('900', _('15 minutes'));
		o.value('1200', _('20 minutes'));
		o.value('1500', _('25 minutes'));
		o.value('1800', _('30 minutes'));

		// LuCI forms have no native collapsible group: rarely used settings live in their own box
		s = m.section(form.TypedSection, 'warp-healer', _('Advanced settings'),
			_('Rarely needed: base Internet check, latency thresholds, logging. Everything else is editable in UCI only.'));
		s.anonymous = true;

		o = s.option(form.Flag, 'log', _('Logging'));
		o.default = '0';
		o.rmempty = false;

		o = s.option(form.Value, 'check_inet1', _('Primary Check IP'), pinginfo);
		o.datatype = 'ipaddr';
		o.default = '8.8.8.8';
		o.placeholder = '8.8.8.8';
		o.rmempty = false;

		o = s.option(form.Value, 'check_inet2', _('Fallback Check IP'), pinginfo);
		o.datatype = 'ipaddr';
		o.default = '1.1.1.1';
		o.placeholder = '1.1.1.1';
		o.rmempty = false;

		o = s.option(form.Flag, 'check_delay', _('Check delay'));
		o.default = '0';
		o.rmempty = false;

		o = s.option(form.Value, 'delay_avg', _('Max delay (ms)'),
			_('Select the max delay value (in milliseconds). If the measured delay exceeds this value, the test will be considered failed. Valid range: 50–1000 ms.'));
		o.datatype = 'range(50,1000)';
		o.default = '150';
		o.placeholder = '150';
		o.rmempty = true;
		o.depends('check_delay', '1');

		o = s.option(form.Value, 'max_http_ms', _('Max HTTPS time (ms)'),
			_('If HTTPS check takes longer than specified (0 = disabled, 500–6000 ms), the endpoint check is considered failed.'));
		o.datatype = 'or(range(0,0),range(500,6000))';
		o.default = '3000';
		o.placeholder = '3000';
		o.rmempty = true;
		o.depends('check_delay', '1');

		o = s.option(form.Value, 'min_speed_kbps', _('Min speed (kbps)'),
			_('Minimum download speed of 2 MB via Cloudflare during periodic checks, search, tuning, or manual check (0 = skip speed check, e.g. 500 kbps).'));
		o.datatype = 'range(0,50000)';
		o.default = '500';
		o.placeholder = '500';
		o.rmempty = true;
		o.depends('check_delay', '1');

		var listTextValue = function (section_id) {
			var cval = this.cfgvalue(section_id);
			if (cval == null)
				cval = this.default;
			var idx = this.keylist ? this.keylist.indexOf(String(cval)) : -1;
			if (idx !== -1 && this.vallist && this.vallist[idx] != null)
				return String(this.vallist[idx]);
			return (cval != null) ? String(cval) : null;
		};

		s = m.section(form.GridSection, 'interface', _('Interfaces'),
			_('Add WARP interfaces (+ / -). Domains are resolved via DoH (1.1.1.1, fallback 1.0.0.1) inside the tunnel; " | " = OR.'));

		s.addremove = true;
		s.anonymous = true;
		s.sortable = true;
		s.handleModalSave = function (modalMap, ev) {
			if (modalMap && Array.isArray(modalMap.children) && modalMap.section) {
				for (var si = 0; si < modalMap.children.length; si++) {
					var opts = modalMap.children[si].children || [];
					for (var oi = 0; oi < opts.length; oi++) {
						if (typeof opts[oi].triggerValidation === 'function')
							opts[oi].triggerValidation(modalMap.section);
					}
				}
			}
			return form.GridSection.prototype.handleModalSave.apply(this, arguments);
		};

		o = s.option(form.ListValue, 'iface', _('Interface'));
		o.optional = false;
		o.rmempty = false;
		var ifaceNames = Object.keys(this.ifaceProtoMap).sort();
		var cfgSections = uci.sections(conf, 'interface') || [];
		for (var ci = 0; ci < cfgSections.length; ci++) {
			var cfgIf = cfgSections[ci].iface;
			if (cfgIf && ifaceNames.indexOf(cfgIf) === -1)
				ifaceNames.push(cfgIf);
		}
		for (var ii = 0; ii < ifaceNames.length; ii++) {
			var ifName = ifaceNames[ii];
			var ifP = this.ifaceProtoMap[ifName];
			o.value(ifName, ifP ? (ifName + ' (' + ifP + ')') : ifName);
		}
		o.validate = function (section_id, value) {
			if (!value)
				return _('Interface must be selected.');
			var proto = self.ifaceProtoMap[value];
			if (proto !== 'amneziawg' && proto !== 'wireguard')
				return _('Selected interface must use AmneziaWG or WireGuard protocol.');
			// the modal's NamedSection knows only its own row, so read the rows from the shared data
			var sids = (this.map.data.sections(this.map.config, 'interface') || [])
				.map(function (s) { return s['.name']; });
			for (var i = 0; i < sids.length; i++) {
				if (sids[i] === section_id)
					continue;
				var otherVal = this.formvalue(sids[i]);
				if (otherVal == null || otherVal === '')
					otherVal = uci.get('warp-healer', sids[i], 'iface');
				if (otherVal === value)
					return _('This interface is already configured in another row.');
			}
			return true;
		};

		o = s.option(form.DynamicList, 'checks', _('Checks (domain, IP)'),
			_('Domain, IP, ping:host, tcp:host:port'));
		o.datatype = 'string';
		o.placeholder = 'ntc.party';
		o.optional = false;
		o.rmempty = false;
		o.validate = function (section_id, value) {
			var elem = this.getUIElement(section_id);
			var vals = elem ? elem.getValue() : (Array.isArray(value) ? value : (value ? [value] : []));
			vals = vals.map(function (v) { return String(v).trim(); }).filter(Boolean);
			if (!vals.length)
				return _('Add at least one check target.');
			for (var i = 0; i < vals.length; i++) {
				var parts = vals[i].split('|');
				for (var j = 0; j < parts.length; j++) {
					var p = parts[j].trim().replace(/^curl:/i, '');
					if (/^http:\/\//i.test(p))
						return _('http:// is unsupported; use domain, https://, ping:host, or tcp:host:port.');
				}
			}
			return true;
		};

		o = s.option(form.ListValue, 'node_mode', _('Node filter'),
			_('By IATA code'));
		o.value('disabled', _('No filtering'));
		o.value('include', _('Include only'));
		o.value('exclude', _('Exclude'));
		o.default = 'disabled';
		o.rmempty = false;
		o.textvalue = listTextValue;

		o = s.option(form.DynamicList, 'nodes', _('Nodes (IATA)'),
			_('E.g. HEL, ARN, DME'));
		o.datatype = 'string';
		o.placeholder = 'HEL';
		o.rmempty = true;
		o.validate = function (section_id, value) {
			var elem = this.getUIElement(section_id);
			var vals = elem ? elem.getValue() : (Array.isArray(value) ? value : (value ? [value] : []));
			for (var i = 0; i < vals.length; i++) {
				var v = String(vals[i]).trim();
				if (v && !/^[A-Za-z0-9_-]{2,8}$/.test(v))
					return _('Use 3-letter IATA node codes (e.g. HEL, ARN, DME).');
			}
			return true;
		};

		o = s.option(form.ListValue, 'awg_autotune', _('AWG autotune'),
			_('Tune on fail'));
		o.value('0', _('Disabled'));
		o.value('1', _('After 1 failed round'));
		o.value('2', _('After 2 failed rounds (rec.)'));
		o.default = '2';
		o.rmempty = false;
		o.textvalue = listTextValue;

		var pageHeader = E('div', { 'style': 'margin-bottom:12px;' }, [
			E('h2', { 'style': 'display:flex;align-items:center;gap:10px;flex-wrap:wrap;margin-bottom:4px;' }, [
				E('span', {}, _('WARP-Healer')),
				E('span', {
					'id': 'warp-healer-header-badges',
					'style': 'display:inline-flex;align-items:center;gap:8px;flex-wrap:wrap;'
				}, this.renderHeaderBadges(data[2]))
			]),
			E('div', { 'class': 'cbi-map-descr' },
				_('Monitors WARP availability via WireGuard/AmneziaWG and automatically changes the endpoint and port if connection issues are detected.'))
		]);
		var statusBox = this.renderStatusBox(data[2], data[3]);
		this.lastStatus = data[2];
		this.lastLog = data[3];
		this.notifyUpdateIfNeeded(data[2]);

		return m.render().then(function (mapEl) {
			var container = E('div', {}, [ pageHeader, statusBox, mapEl ]);
			poll.add(function () {
				return self.refreshStatusBox(false);
			}, 5);
			return container;
		});
	}
});
