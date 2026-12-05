"""Retrieval from Azure AI Search: hybrid (keyword + vector) query with the semantic ranker.

The index vectorizer turns the query text into a vector inside AI Search, so the app needs only the
Search Index Data Reader role (Entra ID, no keys) and never calls the embedding model itself.
"""

from __future__ import annotations

from typing import Any

from azure.search.documents.aio import SearchClient
from azure.search.documents.models import QueryType, VectorizableTextQuery

from knowledge import Chunk

SEMANTIC_CONFIG = "default"
VECTOR_FIELD = "contentVector"
SEARCH_TIMEOUT_S = 10


class AzureSearchRetriever:
    def __init__(self, endpoint: str, index_name: str, credential: Any) -> None:
        self._client = SearchClient(endpoint=endpoint, index_name=index_name, credential=credential)

    async def __call__(self, query: str, top_k: int = 4) -> list[Chunk]:
        results = await self._client.search(
            search_text=query,
            vector_queries=[VectorizableTextQuery(text=query, k_nearest_neighbors=20, fields=VECTOR_FIELD)],
            query_type=QueryType.SEMANTIC,
            semantic_configuration_name=SEMANTIC_CONFIG,
            select=["source", "section", "content"],
            top=top_k,
            timeout=SEARCH_TIMEOUT_S,
        )
        return [Chunk(doc["source"], doc["section"], doc["content"]) async for doc in results]

    async def close(self) -> None:
        await self._client.close()
