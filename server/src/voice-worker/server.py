"""Yappa's voice cloning worker for custom text to speech voices.

Taken from the Synopti bot's worker (same protocol, same Chatterbox model
handling); the only change is that the address it listens on is set with
VOICE_BIND, because Yappa's backend reaches it over the compose network.
Model weights are lazy-loaded and released after idle time.
"""
import contextlib, base64, gc, hashlib, hmac, io, json, os, re, subprocess, tempfile, threading, time, wave
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from voice_cache import VoiceConditioningCache
from activity import ActiveCallLeases
from speech_settings import capabilities_for_engine, parse_speech_settings, generate_speech

KEY = Path(os.environ.get('WORKER_TOKEN_FILE', '/run/secrets/worker-token')).read_text().strip()
DEVICE = os.environ.get('VOICE_DEVICE', 'cuda')
ENGINE = os.environ.get('VOICE_ENGINE', 'nano').lower()
if ENGINE not in ('nano', 'v3'):
    raise ValueError('VOICE_ENGINE must be nano or v3')
MODEL_LABEL = 'Chatterbox Multilingual V3' if ENGINE == 'v3' else 'Chatterbox Nano'
PREPARE_KWARGS = {'exaggeration': 0.5} if ENGINE == 'v3' else {'exaggeration': 0.0, 'norm_loudness': True}
COLD_GPU_MIB = 5000 if ENGINE == 'v3' else 3500
WARM_GPU_MIB = 1500 if ENGINE == 'v3' else 1200
PORT = int(os.environ.get('VOICE_PORT', '8799'))
MAX_UTIL = int(os.environ.get('MAX_GPU_UTIL', '45'))
IDLE_SECONDS = int(os.environ.get('IDLE_SECONDS', '1800'))
VOICE_CACHE_SIZE = int(os.environ.get('VOICE_CACHE_SIZE', '32'))
lock = threading.Lock()
activity_lock = threading.Lock()
active_calls = ActiveCallLeases()
model = None
voice_conditionals = VoiceConditioningCache(VOICE_CACHE_SIZE)
last_used = 0
last_seconds = None
last_error = None

def capacity():
    with activity_lock:call_active=active_calls.active()
    if DEVICE != 'cuda':
        load = os.getloadavg()[0]
        limit = max(2, (os.cpu_count() or 4)*0.6)
        cpu_ready=load < limit or call_active
        return {'available':cpu_ready, 'device':'cpu','loadAverage1m':round(load,2),'reason':None if cpu_ready else 'CPU load is high'}
    try:
        line = subprocess.check_output(['nvidia-smi','--query-gpu=memory.free,utilization.gpu','--format=csv,noheader,nounits'],timeout=3,text=True).splitlines()[0]
        free, util = [int(x.strip()) for x in line.split(',')]
        load = os.getloadavg()[0]
        limit = (os.cpu_count() or 4)*0.65
        memory_ready = free >= (WARM_GPU_MIB if model else COLD_GPU_MIB)
        gpu_ready = util < MAX_UTIL
        # A joined voice call is the user's explicit request for TTS. In that
        # case trust the GPU memory/utilization checks and ignore unrelated
        # host load average, which can include I/O-waiting processes.
        cpu_ready = load < limit or call_active
        reason = None if memory_ready and gpu_ready and cpu_ready else 'GPU memory is low' if not memory_ready else 'GPU is busy' if not gpu_ready else 'CPU load is high'
        return {'available':memory_ready and gpu_ready and cpu_ready, 'freeMiB':free,'utilization':util,'device':'cuda','loadAverage1m':round(load,2),'reason':reason}
    except Exception:
        return {'available':False, 'device':'cuda', 'reason':'GPU status unavailable'}

def load_model():
    global model
    import torch
    import soundfile as sf
    torch.set_num_threads(int(os.environ.get('VOICE_THREADS','4')))
    if model is None:
        if ENGINE == 'v3':
            from chatterbox.mtl_tts import ChatterboxMultilingualTTS
            model=ChatterboxMultilingualTTS.from_local(os.environ['VOICE_MODEL_DIR'],device=DEVICE,t3_model='v3')
        else:
            from chatterbox.tts_turbo import ChatterboxTurboTTS
            model=ChatterboxTurboTTS.from_local(os.environ['VOICE_MODEL_DIR'],device=DEVICE,nano=True)
        model._synopti_default=model.conds
    return torch,sf

def warm_for_active_call():
    global last_used,last_error
    if not lock.acquire(False):return
    try:
        with activity_lock:
            if not active_calls.active() or model is not None:return
        # Keep a call ready when the GPU has room, while still honoring its
        # utilization and memory safeguards. The CPU-load gate applies to live
        # synthesis, not to loading idle weights into otherwise-free VRAM.
        status=capacity()
        if DEVICE=='cuda' and (status.get('freeMiB',0)<COLD_GPU_MIB or status.get('utilization',100)>=MAX_UTIL):return
        load_model();last_error=None
    except Exception as exc:
        last_error=type(exc).__name__
    finally:
        last_used=time.monotonic();lock.release()

def warm_thread():
    threading.Thread(target=warm_for_active_call,daemon=True).start()

def unload():
    global model
    model = None
    voice_conditionals.clear()
    gc.collect()
    try:
        import torch
        if torch.cuda.is_available(): torch.cuda.empty_cache()
    except ImportError: pass

def reaper():
    while True:
        time.sleep(10)
        with activity_lock:
            active=active_calls.active()
            if model and not active and time.monotonic()-last_used > IDLE_SECONDS and lock.acquire(False):
                try: unload()
                finally: lock.release()

class Handler(BaseHTTPRequestHandler):
    def log_message(self,*args): pass
    def send(self,status,data,kind='application/json'):
        if kind=='application/json': data=json.dumps(data).encode()
        self.send_response(status);self.send_header('Content-Type',kind);self.send_header('Content-Length',str(len(data)));self.end_headers()
        try:self.wfile.write(data)
        except (BrokenPipeError,ConnectionResetError):pass
    def allowed(self):
        if not hmac.compare_digest(self.headers.get('Authorization',''), 'Bearer '+KEY):
            self.send(401,{'error':'Unauthorized'});return False
        return True
    def do_GET(self):
        if not self.allowed(): return
        if self.path!='/status':self.send(404,{});return
        with activity_lock:active_count=active_calls.count()
        self.send(200,{**capacity(),'busy':lock.locked(),'warm':model is not None,'activeCalls':active_count,'lastSeconds':last_seconds,'lastError':last_error,'model':MODEL_LABEL,'speechCapabilities':capabilities_for_engine(ENGINE),'cachedVoices':voice_conditionals.keys,'voiceCacheHits':voice_conditionals.hits,'voiceCacheMisses':voice_conditionals.misses})
    def do_POST(self):
        global model,last_used,last_seconds,last_error
        if not self.allowed(): return
        if self.path=='/activity':
            try:
                size=int(self.headers.get('Content-Length','0'))
                if not 0<size<=2048:raise ValueError()
                body=json.loads(self.rfile.read(size));guild_id=body.get('guildId');active=body.get('active')
                if not isinstance(guild_id,str) or not re.fullmatch(r'\d{17,22}',guild_id) or not isinstance(active,bool):raise ValueError()
            except Exception:self.send(400,{'error':'Invalid activity request'});return
            with activity_lock:
                active_count=active_calls.set(guild_id,active)
                last_used=time.monotonic()
            self.send(200,{'ok':True,'activeCalls':active_count})
            if active and model is None:warm_thread()
            return
        if self.path!='/synthesize':self.send(404,{});return
        try:
            size=int(self.headers.get('Content-Length','0'))
            if not 0<size<4000000: self.send(413,{'error':'Request too large'});return
            body=json.loads(self.rfile.read(size));text=body['text'];voice_id=body.get('voiceId');reference=body.get('reference');settings=parse_speech_settings(body.get('speechSettings'),ENGINE)
            if not isinstance(text,str) or not 1<=len(text)<=450:raise ValueError()
            if voice_id is not None and (not isinstance(voice_id,str) or not re.fullmatch(r'[a-f0-9-]{36}',voice_id)):raise ValueError()
        except Exception:self.send(400,{'error':'Invalid speech request'});return
        if not lock.acquire(False):self.send(429,{'error':'Worker busy'});return
        started=time.monotonic()
        try:
            if not capacity()['available']:
                self.send(503,{'error':'Worker is yielding to other work'});return
            torch,sf=load_model()
            if voice_id is not None:
                cache_hit=voice_conditionals.activate(voice_id,model)
                if cache_hit is None:
                    if not reference:
                        self.send(409,{'error':'Voice conditioning cache miss'});return
                    raw=base64.b64decode(reference,validate=True)
                    with tempfile.TemporaryDirectory(prefix='yappa-voice-') as tmp:
                        ref=str(Path(tmp)/'reference.wav');Path(ref).write_bytes(raw)
                        with wave.open(ref) as w:
                            seconds=w.getnframes()/w.getframerate()
                            if not 6<=seconds<=31:raise ValueError('Invalid reference duration')
                        voice_conditionals.activate(voice_id,model,ref,PREPARE_KWARGS)
            elif reference:
                raw=base64.b64decode(reference,validate=True);voice_id=hashlib.sha256(raw).hexdigest()
                cache_hit=voice_conditionals.activate(voice_id,model)
                if cache_hit is None:
                    with tempfile.TemporaryDirectory(prefix='yappa-voice-') as tmp:
                        ref=str(Path(tmp)/'reference.wav');Path(ref).write_bytes(raw)
                        with wave.open(ref) as w:
                            seconds=w.getnframes()/w.getframerate()
                            if not 6<=seconds<=31:raise ValueError('Invalid reference duration')
                        voice_conditionals.activate(voice_id,model,ref,PREPARE_KWARGS)
            else:model.conds=model._synopti_default
            with torch.inference_mode(), open(os.devnull, 'w') as sink, contextlib.redirect_stdout(sink):
                audio=generate_speech(model,text,settings,ENGINE)
                buf=io.BytesIO();sf.write(buf,audio.squeeze(0).detach().cpu().numpy(),model.sr,format='WAV',subtype='PCM_16')
                last_seconds=round(time.monotonic()-started,2);last_error=None
                self.send(200,buf.getvalue(),'audio/wav')
        except Exception as exc:
            last_error=type(exc).__name__
            unload();self.send(500,{'error':'Voice generation failed; see worker readiness'})
        finally:last_used=time.monotonic();lock.release()

threading.Thread(target=reaper,daemon=True).start()
ThreadingHTTPServer((os.environ.get('VOICE_BIND','127.0.0.1'),PORT),Handler).serve_forever()
