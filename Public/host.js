document.addEventListener('DOMContentLoaded', () => {
    // =============================================
    // State
    // =============================================
    let autoScroll = true;
    let logWs = null;
    let serviceRunning = false;

    const featureToggles = [
        'allowHostAudio',
        'allowClientCamera',
        'allowClientMic',
        'allowHostMicToClient',
        'allowClientMuteControl'
    ];

    const saveStatus = document.getElementById('save-status');
    const logContainer = document.getElementById('log-container');

    // =============================================
    // Initial Load
    // =============================================
    loadSettings();
    pollStatus();
    setInterval(pollStatus, 5000);
    connectLogStream();

    // Detect IP for display
    document.getElementById('meta-ip').textContent = window.location.hostname;

    // =============================================
    // Settings Management
    // =============================================
    function loadSettings() {
        fetch('/settings')
            .then(r => r.json())
            .then(settings => {
                featureToggles.forEach(id => {
                    document.getElementById(id).checked = settings[id];
                });
                document.getElementById('maintenanceMode').checked = settings.maintenanceMode || false;
                document.getElementById('runOnStartup').checked = settings.runOnStartup || false;
                
                // Load config fields
                document.getElementById('rdpPassword').value = settings.rdpPassword || '';
                document.getElementById('rdpPort').value = settings.rdpPort || 8080;
                document.getElementById('controlPort').value = settings.controlPort || 8081;
            })
            .catch(err => {
                showSaveStatus('ERROR LOADING SETTINGS', 'error');
            });
    }

    // Feature toggles
    featureToggles.forEach(id => {
        document.getElementById(id).addEventListener('change', () => saveFeatureSettings());
    });

    function saveFeatureSettings() {
        const settings = {};
        featureToggles.forEach(id => {
            settings[id] = document.getElementById(id).checked;
        });

        showSaveStatus('SAVING...', 'info');

        fetch('/settings', {
            method: 'POST',
            headers: { 'Content-Type': 'application/json' },
            body: JSON.stringify(settings)
        })
        .then(r => {
            if (r.ok) showSaveStatus('SETTINGS APPLIED', 'success');
            else throw new Error('Failed');
        })
        .catch(() => showSaveStatus('ERROR SAVING', 'error'));
    }

    // Config settings
    window.saveConfigSettings = function() {
        const settings = {};
        featureToggles.forEach(id => {
            settings[id] = document.getElementById(id).checked;
        });
        
        settings.rdpPassword = document.getElementById('rdpPassword').value;
        settings.rdpPort = parseInt(document.getElementById('rdpPort').value);
        settings.controlPort = parseInt(document.getElementById('controlPort').value);

        showSaveStatus('APPLYING CONFIGURATION...', 'info');

        fetch('/settings', {
            method: 'POST',
            headers: { 'Content-Type': 'application/json' },
            body: JSON.stringify(settings)
        })
        .then(r => {
            if (r.ok) showSaveStatus('CONFIGURATION APPLIED', 'success');
            else throw new Error('Failed');
        })
        .catch(() => showSaveStatus('ERROR APPLYING CONFIG', 'error'));
    };

    // Maintenance Mode toggle
    document.getElementById('maintenanceMode').addEventListener('change', (e) => {
        const enabled = e.target.checked;
        showSaveStatus('UPDATING MAINTENANCE MODE...', 'info');

        fetch('/maintenance', {
            method: 'POST',
            headers: { 'Content-Type': 'application/json' },
            body: JSON.stringify({ enabled })
        })
        .then(r => {
            if (r.ok) {
                showSaveStatus(enabled ? '🚧 MAINTENANCE MODE ON' : 'MAINTENANCE MODE OFF', enabled ? 'warning' : 'success');
            } else throw new Error('Failed');
        })
        .catch(() => showSaveStatus('ERROR', 'error'));
    });

    // Startup toggle
    document.getElementById('runOnStartup').addEventListener('change', () => {
        showSaveStatus('CONFIGURING STARTUP...', 'info');

        fetch('/startup/toggle', { method: 'POST' })
            .then(r => r.json())
            .then(result => {
                document.getElementById('runOnStartup').checked = result.runOnStartup;
                if (result.success) {
                    showSaveStatus(result.runOnStartup ? 'STARTUP ENABLED' : 'STARTUP DISABLED', 'success');
                } else {
                    showSaveStatus('STARTUP CHANGE FAILED (need root)', 'error');
                }
            })
            .catch(() => showSaveStatus('ERROR', 'error'));
    });

    function showSaveStatus(text, type) {
        const colors = {
            success: { bg: 'rgba(48,209,88,0.08)', color: '#30D158', border: 'rgba(48,209,88,0.15)' },
            error:   { bg: 'rgba(255,69,58,0.08)', color: '#FF453A', border: 'rgba(255,69,58,0.15)' },
            info:    { bg: 'rgba(10,132,255,0.08)', color: '#0A84FF', border: 'rgba(10,132,255,0.15)' },
            warning: { bg: 'rgba(255,214,10,0.08)', color: '#FFD60A', border: 'rgba(255,214,10,0.15)' }
        };
        const c = colors[type] || colors.info;
        saveStatus.textContent = text;
        saveStatus.style.background = c.bg;
        saveStatus.style.color = c.color;
        saveStatus.style.borderColor = c.border;

        if (type === 'success') {
            setTimeout(() => {
                saveStatus.textContent = 'ALL SYSTEMS OPERATIONAL';
                saveStatus.style.background = colors.success.bg;
                saveStatus.style.color = colors.success.color;
                saveStatus.style.borderColor = colors.success.border;
            }, 2500);
        }
    }

    // =============================================
    // Service Control
    // =============================================
    window.toggleService = function() {
        const action = serviceRunning ? 'stop' : 'start';
        const btn = document.getElementById('service-btn');
        btn.disabled = true;
        btn.textContent = action === 'stop' ? 'Stopping...' : 'Starting...';

        fetch(`/service/${action}`, { method: 'POST' })
            .then(r => {
                if (r.ok) {
                    // Poll immediately to update UI
                    setTimeout(pollStatus, 1000);
                }
            })
            .catch(err => console.error('Service toggle error:', err))
            .finally(() => {
                btn.disabled = false;
            });
    };

    function pollStatus() {
        fetch('/service/status')
            .then(r => r.json())
            .then(status => {
                serviceRunning = status.running;

                const dot = document.getElementById('status-dot');
                const label = document.getElementById('status-label');
                const btn = document.getElementById('service-btn');

                if (serviceRunning) {
                    dot.classList.add('running');
                    label.textContent = 'Running';
                    btn.textContent = 'Stop Service';
                    btn.className = 'service-btn stop';
                } else {
                    dot.classList.remove('running');
                    label.textContent = 'Stopped';
                    btn.textContent = 'Start Service';
                    btn.className = 'service-btn start';
                }

                // Uptime
                const secs = status.uptime || 0;
                const h = Math.floor(secs / 3600);
                const m = Math.floor((secs % 3600) / 60);
                const s = secs % 60;
                document.getElementById('meta-uptime').textContent =
                    h > 0 ? `${h}h ${m}m` : m > 0 ? `${m}m ${s}s` : `${s}s`;

                // Clients
                document.getElementById('meta-clients').textContent = status.connectedClients || 0;

                // Startup
                document.getElementById('runOnStartup').checked = status.runOnStartup || false;
            })
            .catch(() => {
                document.getElementById('status-label').textContent = 'Unreachable';
                document.getElementById('status-dot').classList.remove('running');
            });
    }

    // =============================================
    // Log Streaming
    // =============================================
    function connectLogStream() {
        const protocol = window.location.protocol === 'https:' ? 'wss:' : 'ws:';
        logWs = new WebSocket(`${protocol}//${window.location.host}/logs`);

        logWs.onopen = () => {
            logContainer.innerHTML = '';
            appendLog('[Log stream connected]', 'system');
        };

        logWs.onmessage = (event) => {
            appendLog(event.data);
        };

        logWs.onclose = () => {
            appendLog('[Log stream disconnected — reconnecting in 3s]', 'system');
            setTimeout(connectLogStream, 3000);
        };

        logWs.onerror = () => {
            // Will trigger onclose
        };
    }

    function appendLog(text, type) {
        const line = document.createElement('div');
        line.className = 'log-line';

        if (type === 'system') {
            line.style.color = '#636e7b';
            line.style.fontStyle = 'italic';
            line.textContent = text;
        } else {
            // Parse: [timestamp] [LEVEL] [source:line] message
            const match = text.match(/^\[(.+?)\] \[(\w+)\] (.+)/);
            if (match) {
                const ts = document.createElement('span');
                ts.className = 'ts';
                ts.textContent = `[${match[1]}] `;

                const lvl = document.createElement('span');
                lvl.className = `lvl-${match[2]}`;
                lvl.textContent = `[${match[2]}] `;

                const msg = document.createTextNode(match[3]);
                line.appendChild(ts);
                line.appendChild(lvl);
                line.appendChild(msg);
            } else {
                line.textContent = text;
            }
        }

        logContainer.appendChild(line);

        // Limit DOM nodes
        while (logContainer.children.length > 1000) {
            logContainer.removeChild(logContainer.firstChild);
        }

        if (autoScroll) {
            logContainer.scrollTop = logContainer.scrollHeight;
        }
    }

    window.clearLogs = function() {
        logContainer.innerHTML = '';
        appendLog('[Logs cleared]', 'system');
    };

    window.toggleAutoScroll = function() {
        autoScroll = !autoScroll;
        const btn = document.getElementById('autoscroll-btn');
        btn.textContent = `Auto-scroll: ${autoScroll ? 'ON' : 'OFF'}`;
    };
});
