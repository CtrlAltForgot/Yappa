"""Supported Nano sampling controls, keeping legacy speech behavior by default.

These controls affect sampling, not a promised accent or language override.
Reference conditioning, default voice and watermarking remain upstream behavior.
"""
import math

CAPABILITIES = {
    'model': 'Chatterbox Nano',
    'languages': ['en'],
    'referenceTranscript': False,
    'accentPrompt': False,
    'cfgWeight': False,
    'exaggeration': False,
    'sampling': ['temperature', 'top_p', 'top_k', 'repetition_penalty'],
}

V3_CAPABILITIES = {
    **CAPABILITIES,
    'model': 'Chatterbox Multilingual V3',
    'sampling': ['temperature', 'top_p', 'repetition_penalty'],
}


def capabilities_for_engine(engine='nano'):
    if engine == 'nano':
        return CAPABILITIES
    if engine == 'v3':
        return V3_CAPABILITIES
    raise ValueError('Unknown voice engine')


def parse_speech_settings(settings=None, engine='nano'):
    if settings is None:
        return {}
    if not isinstance(settings, dict):
        raise ValueError('Speech settings must be an object')
    supported = set(capabilities_for_engine(engine)['sampling'])
    if set(settings) - supported:
        raise ValueError('Unsupported voice setting')
    result = {}
    limits = {'temperature': (0.4, 1.2), 'top_p': (0.5, 1.0), 'repetition_penalty': (1.0, 2.0)}
    for key, value in settings.items():
        if key == 'top_k':
            if type(value) != int or not 1 <= value <= 1000:
                raise ValueError('top_k must be an integer between 1 and 1000')
        elif type(value) not in (int, float) or not math.isfinite(value) or not limits[key][0] <= value <= limits[key][1]:
            raise ValueError(f'Invalid {key}')
        result[key] = value
    return result


def generate_speech(model, text, settings=None, engine='nano'):
    options = parse_speech_settings(settings, engine)
    if engine == 'v3':
        return model.generate(text, language_id='en', **options)
    return model.generate(text, **options)
