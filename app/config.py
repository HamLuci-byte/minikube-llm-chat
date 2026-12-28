"""Settings, all read from environment variables."""

import os
from dataclasses import dataclass, fields


@dataclass(frozen=True)
class Settings:
    ollama_url: str = "http://ollama:11434"
    model: str = "llama3.2:1b"
    max_concurrent: int = 2
    max_queue: int = 8
    max_message_chars: int = 2000
    max_history_turns: int = 10
    num_predict: int = 512
    request_timeout: float = 120.0
    retry_after: int = 10
    api_key: str = ""

    @classmethod
    def from_env(cls) -> "Settings":
        """Each field can be set by its upper-case name, for example MAX_QUEUE."""
        values = {
            f.name: f.type(os.environ[f.name.upper()])
            for f in fields(cls)
            if f.name.upper() in os.environ
        }
        return cls(**values)
