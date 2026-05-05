let ws;
let pc;
let dataChannel;

const loginModal = document.getElementById('login-modal');
const passwordInput = document.getElementById('password-input');
const loginButton = document.getElementById('login-button');
const loginError = document.getElementById('login-error');
const video = document.getElementById('remote-video');

loginButton.addEventListener('click', () => {
    connect(passwordInput.value);
});

passwordInput.addEventListener('keypress', (e) => {
    if (e.key === 'Enter') {
        connect(passwordInput.value);
    }
});

// Auto-login on load
window.addEventListener('load', () => {
    const savedPassword = localStorage.getItem('rdp_password');
    if (savedPassword) {
        passwordInput.value = savedPassword;
        connect(savedPassword);
    }
});

function connect(password) {
    loginError.style.display = 'none';
    const protocol = window.location.protocol === 'https:' ? 'wss:' : 'ws:';
    ws = new WebSocket(`${protocol}//${window.location.host}/ws`);
    
    ws.onopen = () => {
        ws.send(JSON.stringify({ type: 'auth', password: password }));
    };
    
    ws.onmessage = async (event) => {
        const msg = JSON.parse(event.data);
        
        switch (msg.type) {
            case 'auth_success':
                // Save password for future use
                localStorage.setItem('rdp_password', password);
                
                loginModal.style.display = 'none';
                video.style.display = 'block';
                document.getElementById('controls').style.display = 'flex';
                startWebRTC();
                break;
            case 'auth_error':
                loginError.style.display = 'block';
                localStorage.removeItem('rdp_password'); // Clear invalid password
                ws.close();
                break;
            case 'settings_update':
                handleSettingsUpdate(msg.settings);
                break;
            case 'display_list':
                updateMonitorList(msg.displays);
                
                // Auto-apply saved monitor or default to first one
                const savedMonitor = localStorage.getItem('rdp_last_monitor');
                if (savedMonitor) {
                    applyMonitorSelection(savedMonitor);
                } else if (msg.displays.length > 0) {
                    // Default to first monitor if nothing saved
                    applyMonitorSelection(msg.displays[0].id.toString());
                }
                break;

            case 'answer':

                if (pc) {
                    await pc.setRemoteDescription(new RTCSessionDescription({ type: 'answer', sdp: msg.sdp }));
                }
                break;
            case 'candidate':
                if (pc) {
                    await pc.addIceCandidate(new RTCIceCandidate(msg.candidate));
                }
                break;
            
            // Hardware kill-switch enforcement from host
            case 'force_stop_camera':
                if (camStreamEnabled) stopCamera();
                break;
            case 'force_stop_mic':
                if (micStreamEnabled) stopMic();
                break;
            case 'maintenance_mode':
                showMaintenanceOverlay(msg.enabled);
                break;
            case 'service_stopped':
                showMaintenanceOverlay(true, 'Service has been stopped by the host.');
                break;
        }
    };
    
    ws.onerror = (err) => {
        console.error("WebSocket error", err);
    };
}

function updateMonitorList(displays) {
    const select = document.getElementById('monitor-select');
    select.innerHTML = '<option value="">Select Monitor</option>';
    
    // Add Multi Monitor option first
    const multiOption = document.createElement('option');
    multiOption.value = "multi";
    multiOption.textContent = "🖥️ Multi Monitor (All Screens)";
    select.appendChild(multiOption);
    
    displays.forEach((display, index) => {
        const option = document.createElement('option');
        option.value = display.id;
        option.textContent = `Monitor ${index + 1} (${display.width}x${display.height})`;
        select.appendChild(option);
    });
    
    // Also add an option for "Refresh List"
    const refreshOption = document.createElement('option');
    refreshOption.value = "refresh";
    refreshOption.textContent = "🔄 Refresh Displays";
    select.appendChild(refreshOption);
    
    // Auto-restore previous monitor selection if any
    const savedMonitor = localStorage.getItem('rdp_last_monitor');
    if (savedMonitor) {
        select.value = savedMonitor;
    }
}

document.getElementById('monitor-select').addEventListener('change', (e) => {
    const val = e.target.value;
    if (!val) return;
    
    if (val === "refresh") {
        ws.send(JSON.stringify({ type: 'auth', password: passwordInput.value }));
        e.target.value = "";
        return;
    }
    
    applyMonitorSelection(val);
});

function applyMonitorSelection(val) {
    localStorage.setItem('rdp_last_monitor', val);
    if (val === "multi") {
        ws.send(JSON.stringify({
            type: 'select_display',
            id: "multi"
        }));
    } else {
        ws.send(JSON.stringify({
            type: 'select_display',
            id: parseInt(val)
        }));
    }
}




async function startWebRTC() {
    pc = new RTCPeerConnection({
        iceServers: [] // LAN only
    });
    
    pc.onicecandidate = (event) => {
        if (event.candidate) {
            ws.send(JSON.stringify({
                type: 'candidate',
                candidate: event.candidate
            }));
        }
    };

    pc.onnegotiationneeded = async () => {
        console.log("Renegotiation needed...");
        const offer = await pc.createOffer();
        await pc.setLocalDescription(offer);
        ws.send(JSON.stringify({
            type: 'offer',
            sdp: pc.localDescription.sdp
        }));
    };
    
    pc.ontrack = (event) => {
        console.log("Track received:", event.track.kind);
        if (event.streams && event.streams[0]) {
            video.srcObject = event.streams[0];
        } else {
            video.srcObject = new MediaStream([event.track]);
        }
        video.play().catch(e => console.error("Error playing video", e));
    };

    
    // Create data channel for input
    dataChannel = pc.createDataChannel('input-channel');
    dataChannel.onopen = () => {
        console.log("Data channel open");
        setupInputListeners();
    };
    

    pc.ondatachannel = (event) => {
        const channel = event.channel;
        if (channel.label === 'audio-channel') {
            channel.binaryType = 'arraybuffer';
            channel.onmessage = (e) => {
                if (e.data instanceof ArrayBuffer) {
                    // console.log("Audio chunk received:", e.data.byteLength);
                    playAudioChunk(e.data);
                }
            };
        } else if (channel.label === 'host-mic-channel') {
            channel.binaryType = 'arraybuffer';
            channel.onmessage = (e) => {
                if (e.data instanceof ArrayBuffer) {
                    playHostMicChunk(e.data);
                }
            };
        }
    };
    
    // Add transceiver to receive video
    pc.addTransceiver('video', { direction: 'recvonly' });
    
    const offer = await pc.createOffer();
    await pc.setLocalDescription(offer);
    
    ws.send(JSON.stringify({
        type: 'offer',
        sdp: offer.sdp
    }));
}


// Input handling
let touchMode = 'default';
let lastTouchX = 0;
let lastTouchY = 0;
let touchStartTime = 0;
let longPressTimer = null;

const touchSelect = document.getElementById('touch-select');
const micAudioBtn = document.getElementById('mic-audio-btn');
const desktopAudioBtn = document.getElementById('desktop-audio-btn');
const hostMuteBtn = document.getElementById('host-mute-btn');
const fullscreenBtn = document.getElementById('fullscreen-btn');
const keyboardBtn = document.getElementById('keyboard-btn');
const clientCamBtn = document.getElementById('client-cam-btn');
const clientMicBtn = document.getElementById('client-mic-btn');
const virtualKeyboard = document.getElementById('virtual-keyboard');

let audioStreamEnabled = false;
let hostMicEnabled = false;
let micStreamEnabled = false;
let camStreamEnabled = false;
let localStream = null;
let audioContext = null;
let hostMicContext = null;
let audioWorkletNode = null;
let hostMicWorkletNode = null;
let hostSettings = null;

function handleSettingsUpdate(settings) {
    hostSettings = settings;
    document.getElementById('group-host-audio').style.display = settings.allowHostAudio ? 'flex' : 'none';
    document.getElementById('group-host-mic').style.display = settings.allowHostMicToClient ? 'flex' : 'none';
    document.getElementById('group-host-mute').style.display = settings.allowClientMuteControl ? 'flex' : 'none';
    document.getElementById('group-client-cam').style.display = settings.allowClientCamera ? 'flex' : 'none';
    document.getElementById('group-client-mic').style.display = settings.allowClientMic ? 'flex' : 'none';

    // Enforce active states
    if (!settings.allowHostAudio && audioStreamEnabled) {
        audioStreamEnabled = false;
        document.getElementById('desktop-audio-btn').classList.remove('active');
    }
    if (!settings.allowHostMicToClient && hostMicEnabled) {
        hostMicEnabled = false;
        document.getElementById('host-mic-btn').classList.remove('active');
    }
    if (!settings.allowClientCamera && camStreamEnabled) {
        stopCamera();
    }
    if (!settings.allowClientMic && micStreamEnabled) {
        stopMic();
    }
}

let nextAudioTime = 0;
function playAudioChunk(arrayBuffer) {
    if (!audioContext) {
        audioContext = new (window.AudioContext || window.webkitAudioContext)();
    }
    if (audioContext.state === 'suspended') return;
    
    const int16s = new Int16Array(arrayBuffer);
    const numChannels = 2;
    const sampleRate = 48000;
    const length = int16s.length / numChannels;
    
    if (length <= 0) return;
    
    const audioBuffer = audioContext.createBuffer(numChannels, length, sampleRate);
    const left = audioBuffer.getChannelData(0);
    const right = audioBuffer.getChannelData(1);
    
    for (let i = 0; i < length; i++) {
        left[i] = int16s[i * 2] / 32768.0;
        right[i] = int16s[i * 2 + 1] / 32768.0;
    }
    
    const source = audioContext.createBufferSource();
    source.buffer = audioBuffer;
    source.connect(audioContext.destination);
    
    if (nextAudioTime < audioContext.currentTime) {
        nextAudioTime = audioContext.currentTime + 0.1;
    }
    source.start(nextAudioTime);
    nextAudioTime += audioBuffer.duration;
}

let nextHostMicTime = 0;
function playHostMicChunk(arrayBuffer) {
    if (!hostMicContext) {
        hostMicContext = new (window.AudioContext || window.webkitAudioContext)();
    }
    if (hostMicContext.state === 'suspended') return;

    const int16s = new Int16Array(arrayBuffer);
    const audioBuffer = hostMicContext.createBuffer(1, int16s.length, 48000);
    const data = audioBuffer.getChannelData(0);
    for (let i = 0; i < int16s.length; i++) data[i] = int16s[i] / 32768.0;

    const source = hostMicContext.createBufferSource();
    source.buffer = audioBuffer;
    source.connect(hostMicContext.destination);
    
    if (nextHostMicTime < hostMicContext.currentTime) {
        nextHostMicTime = hostMicContext.currentTime + 0.1;
    }
    source.start(nextHostMicTime);
    nextHostMicTime += audioBuffer.duration;
}

document.getElementById('desktop-audio-btn').addEventListener('click', () => {
    if (!hostSettings?.allowHostAudio) return;
    audioStreamEnabled = !audioStreamEnabled;
    const btn = document.getElementById('desktop-audio-btn');
    if (audioStreamEnabled) {
        btn.classList.add('active');
        if (audioContext && audioContext.state === 'suspended') audioContext.resume();
    } else {
        btn.classList.remove('active');
    }
    sendInput({ type: 'toggle_audio_stream', enabled: audioStreamEnabled });
});

document.getElementById('host-mic-btn').addEventListener('click', () => {
    if (!hostSettings?.allowHostMicToClient) return;
    hostMicEnabled = !hostMicEnabled;
    const btn = document.getElementById('host-mic-btn');
    if (hostMicEnabled) {
        btn.classList.add('active');
        if (hostMicContext && hostMicContext.state === 'suspended') hostMicContext.resume();
    } else {
        btn.classList.remove('active');
    }
    sendInput({ type: 'toggle_host_mic_stream', enabled: hostMicEnabled });
});

document.getElementById('host-mute-btn').addEventListener('click', () => {
    if (!hostSettings?.allowClientMuteControl) return;
    sendInput({ type: 'toggle_host_mute' });
});

function stopCamera() {
    camStreamEnabled = false;
    document.getElementById('client-cam-btn').classList.remove('active');
    sendInput({ type: 'stop_virtual_camera' });
    checkStopLocalStream();
}

function stopMic() {
    micStreamEnabled = false;
    document.getElementById('client-mic-btn').classList.remove('active');
    sendInput({ type: 'stop_virtual_mic' });
    checkStopLocalStream();
}

function checkStopLocalStream() {
    if (!camStreamEnabled && !micStreamEnabled && localStream) {
        localStream.getTracks().forEach(track => track.stop());
        localStream = null;
    }
}

clientCamBtn.addEventListener('click', async () => {
    if (!hostSettings?.allowClientCamera) return;
    if (!camStreamEnabled) {
        try {
            if (!localStream) {
                localStream = await navigator.mediaDevices.getUserMedia({ video: true, audio: true });
            }
            const videoTrack = localStream.getVideoTracks()[0];
            if (videoTrack) {
                pc.addTrack(videoTrack, localStream);
                camStreamEnabled = true;
                clientCamBtn.classList.add('active');
                sendInput({ type: 'start_virtual_camera' });
            }
        } catch (err) {
            console.error('Camera access error:', err);
        }
    } else {
        stopCamera();
    }
});

clientMicBtn.addEventListener('click', async () => {
    if (!hostSettings?.allowClientMic) return;
    if (!micStreamEnabled) {
        try {
            if (!localStream) {
                localStream = await navigator.mediaDevices.getUserMedia({ video: true, audio: true });
            }
            const audioTrack = localStream.getAudioTracks()[0];
            if (audioTrack) {
                pc.addTrack(audioTrack, localStream);
                micStreamEnabled = true;
                clientMicBtn.classList.add('active');
                sendInput({ type: 'start_virtual_mic' });
            }
        } catch (err) {
            console.error('Mic access error:', err);
        }
    } else {
        stopMic();
    }
});

touchSelect.addEventListener('change', (e) => {
    touchMode = e.target.value;
    if (touchMode === 'relative') {
        video.requestPointerLock();
    } else {
        document.exitPointerLock?.();
    }
});

fullscreenBtn.addEventListener('click', () => {
    if (!document.fullscreenElement) {
        document.documentElement.requestFullscreen().catch(err => {
            console.error(`Error: ${err.message}`);
        });
    } else {
        document.exitFullscreen();
    }
});

const toggleKeyboard = () => {
    virtualKeyboard.classList.toggle('active');
};

keyboardBtn.addEventListener('click', toggleKeyboard);

function showMaintenanceOverlay(show, message) {
    let overlay = document.getElementById('maintenance-overlay');
    if (show) {
        if (!overlay) {
            overlay = document.createElement('div');
            overlay.id = 'maintenance-overlay';
            overlay.style.cssText = `
                position: fixed; top: 0; left: 0; width: 100%; height: 100%;
                background: rgba(0,0,0,0.85); display: flex; flex-direction: column;
                align-items: center; justify-content: center; z-index: 99999;
                font-family: -apple-system, BlinkMacSystemFont, sans-serif;
            `;
            overlay.innerHTML = `
                <div style="font-size:64px;margin-bottom:20px">🚧</div>
                <h2 style="color:#FFD60A;margin-bottom:10px;font-size:24px">${message || 'Maintenance Mode'}</h2>
                <p style="color:#8e8e93;font-size:14px;max-width:400px;text-align:center">
                    ${message ? message : 'The server is currently in maintenance mode. Please try again later.'}
                </p>
            `;
            document.body.appendChild(overlay);
        }
    } else if (overlay) {
        overlay.remove();
    }
}

// Setup virtual keyboard events
const setupVirtualKeyboard = () => {
    const keys = document.querySelectorAll('.vk-key');
    
    const handleKeyInteraction = (e, type) => {
        e.preventDefault(); // Prevent text selection/scrolling
        const key = e.currentTarget;
        const code = key.getAttribute('data-code');
        if (!code) return;
        
        if (type === 'keydown') {
            key.classList.add('active');
            sendInput({ type: 'keydown', keyCode: code });
        } else {
            key.classList.remove('active');
            sendInput({ type: 'keyup', keyCode: code });
        }
    };

    keys.forEach(key => {
        key.addEventListener('mousedown', (e) => handleKeyInteraction(e, 'keydown'));
        key.addEventListener('mouseup', (e) => handleKeyInteraction(e, 'keyup'));
        key.addEventListener('mouseleave', (e) => {
            if (key.classList.contains('active')) {
                handleKeyInteraction(e, 'keyup');
            }
        });
        
        key.addEventListener('touchstart', (e) => handleKeyInteraction(e, 'keydown'));
        key.addEventListener('touchend', (e) => handleKeyInteraction(e, 'keyup'));
        key.addEventListener('touchcancel', (e) => handleKeyInteraction(e, 'keyup'));
    });
};

setupVirtualKeyboard();

function sendInput(payload) {
    if (dataChannel && dataChannel.readyState === 'open') {
        dataChannel.send(JSON.stringify(payload));
    }
}

function setupInputListeners() {
    const handleMouseEvent = (type) => (e) => {
        if (touchMode !== 'default' && touchMode !== 'relative') return;
        
        const rect = video.getBoundingClientRect();
        const videoRatio = video.videoWidth / video.videoHeight;
        const containerRatio = rect.width / rect.height;
        
        let actualWidth = rect.width;
        let actualHeight = rect.height;
        let offsetX = 0;
        let offsetY = 0;

        if (containerRatio > videoRatio) {
            actualWidth = rect.height * videoRatio;
            offsetX = (rect.width - actualWidth) / 2;
        } else {
            actualHeight = rect.width / videoRatio;
            offsetY = (rect.height - actualHeight) / 2;
        }

        if (touchMode === 'relative') {
            if (type === 'mousemove') {
                sendInput({ type: 'mousemove_relative', dx: e.movementX, dy: e.movementY });
            } else {
                const x = (e.clientX - rect.left - offsetX) / actualWidth;
                const y = (e.clientY - rect.top - offsetY) / actualHeight;
                sendInput({ type: type, x: x, y: y, button: e.button });
            }
        } else {
            const x = (e.clientX - rect.left - offsetX) / actualWidth;
            const y = (e.clientY - rect.top - offsetY) / actualHeight;
            if (x < 0 || x > 1 || y < 0 || y > 1) return;
            sendInput({ type: type, x: x, y: y, button: e.button });
        }
    };
    
    video.addEventListener('mousemove', handleMouseEvent('mousemove'));
    video.addEventListener('mousedown', handleMouseEvent('mousedown'));
    video.addEventListener('mouseup', handleMouseEvent('mouseup'));

    // --- Touch Gestures ---
    let maxFingers = 0;
    let lastTouchPos = { x: 0, y: 0 };
    let lastTwoFingerCenter = null;

    const toggleControls = () => {
        const controls = document.getElementById('controls');
        controls.classList.toggle('hidden');
    };

    const handleGestureTap = (fingers, pos) => {
        const rect = video.getBoundingClientRect();
        const x = (pos.x - rect.left) / rect.width;
        const y = (pos.y - rect.top) / rect.height;

        switch (fingers) {
            case 1:
                // One finger tap: Left click
                if (touchMode !== 'default') {
                    sendInput({ type: 'mousedown', x: x, y: y, button: 0 });
                    setTimeout(() => sendInput({ type: 'mouseup', x: x, y: y, button: 0 }), 50);
                }
                break;
            case 2:
                // Two finger tap: Right click
                if (touchMode !== 'default') {
                    sendInput({ type: 'mousedown', x: x, y: y, button: 2 });
                    setTimeout(() => sendInput({ type: 'mouseup', x: x, y: y, button: 2 }), 50);
                }
                break;
            case 3:
                // Three finger tap: Toggle Virtual Keyboard (All modes)
                toggleKeyboard();
                break;
            case 4:
                // Four finger tap: Toggle Control Bar (All modes)
                toggleControls();
                break;
        }
    };

    video.addEventListener('touchstart', (e) => {
        if (touchMode !== 'default' || e.touches.length >= 3) {
            e.preventDefault();
        }
        
        maxFingers = Math.max(maxFingers, e.touches.length);
        touchStartTime = Date.now();
        
        const touch = e.touches[0];
        lastTouchX = touch.clientX;
        lastTouchY = touch.clientY;
        lastTouchPos = { x: touch.clientX, y: touch.clientY };

        if (e.touches.length === 1 && touchMode === 'mouse_emu') {
            longPressTimer = setTimeout(() => {
                handleGestureTap(2, lastTouchPos);
                longPressTimer = null;
            }, 600);
        }
    }, { passive: false });

    video.addEventListener('touchmove', (e) => {
        if (e.touches.length === 2) {
            e.preventDefault();
            const t1 = e.touches[0];
            const t2 = e.touches[1];
            const centerX = (t1.clientX + t2.clientX) / 2;
            const centerY = (t1.clientY + t2.clientY) / 2;
            
            if (lastTwoFingerCenter) {
                const dx = centerX - lastTwoFingerCenter.x;
                const dy = centerY - lastTwoFingerCenter.y;
                // Sensibility adjustment for scrolling
                sendInput({ type: 'scroll', deltaX: -dx * 2, deltaY: -dy * 2 });
            }
            lastTwoFingerCenter = { x: centerX, y: centerY };
            return;
        }
        
        lastTwoFingerCenter = null;
        if (touchMode === 'default') return;
        e.preventDefault();
        if (longPressTimer) { clearTimeout(longPressTimer); longPressTimer = null; }
        
        const touch = e.touches[0];
        const dx = touch.clientX - lastTouchX;
        const dy = touch.clientY - lastTouchY;
        
        if (touchMode === 'trackpad' || touchMode === 'relative') {
            sendInput({ type: 'mousemove_relative', dx: dx, dy: dy });
        } else if (touchMode === 'mouse_emu' && e.touches.length === 1) {
            const rect = video.getBoundingClientRect();
            sendInput({ type: 'mousemove', x: (touch.clientX - rect.left) / rect.width, y: (touch.clientY - rect.top) / rect.height, button: 0 });
        }
        
        lastTouchX = touch.clientX;
        lastTouchY = touch.clientY;
        lastTouchPos = { x: touch.clientX, y: touch.clientY };
    }, { passive: false });

    video.addEventListener('touchend', (e) => {
        lastTwoFingerCenter = null;
        if (touchMode === 'default' && maxFingers < 3) {
            maxFingers = 0;
            return;
        }
        e.preventDefault();
        if (longPressTimer) { clearTimeout(longPressTimer); longPressTimer = null; }
        
        const duration = Date.now() - touchStartTime;
        if (e.touches.length === 0) {
            if (duration < 300) {
                handleGestureTap(maxFingers, lastTouchPos);
            }
            maxFingers = 0;
        }
    }, { passive: false });
    
    // Scroll Event
    video.addEventListener('wheel', (e) => {
        e.preventDefault();
        sendInput({
            type: 'scroll',
            deltaX: e.deltaX,
            deltaY: e.deltaY
        });
    }, { passive: false });
    
    video.addEventListener('contextmenu', (e) => e.preventDefault());
    
    const handleKeyEvent = (type) => (e) => {
        // Prevent default browser shortcuts to capture everything for remote
        e.preventDefault();
        sendInput({ type: type, keyCode: e.code });
    };
    
    window.addEventListener('keydown', handleKeyEvent('keydown'));
    window.addEventListener('keyup', handleKeyEvent('keyup'));
}

