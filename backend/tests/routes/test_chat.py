"""Tests for chat endpoint."""



class TestChat:
    async def test_send_message(self, client):
        resp = await client.post("/api/chat", json={"message": "Hello"})
        assert resp.status_code == 200
        data = resp.json()
        assert "message" in data
        assert data["trades"] == []
        assert data["watchlist_changes"] == []

    async def test_chat_history(self, client):
        await client.post("/api/chat", json={"message": "Hello"})
        resp = await client.get("/api/chat/history")
        assert resp.status_code == 200
        messages = resp.json()["messages"]
        assert len(messages) == 2  # user + assistant
        assert messages[0]["role"] == "user"
        assert messages[0]["content"] == "Hello"
        assert messages[1]["role"] == "assistant"


class TestChatMockModeNoApiKey:
    """LLM_MOCK=true must be a full escape hatch: chat works with no API key."""

    async def test_mock_chat_works_without_openrouter_key(self, client, monkeypatch):
        monkeypatch.setenv("LLM_MOCK", "true")
        monkeypatch.delenv("OPENROUTER_API_KEY", raising=False)

        resp = await client.post("/api/chat", json={"message": "buy 5 AAPL"})
        assert resp.status_code == 200
        data = resp.json()
        # A genuine mock response (not the caught-exception fallback) executes the trade.
        assert len(data["trades"]) == 1
        assert data["trades"][0]["status"] == "executed"
        assert data["trades"][0]["ticker"] == "AAPL"
