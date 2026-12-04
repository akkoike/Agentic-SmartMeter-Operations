"""Builds the Azure AI Search index for the avatar from the repository's Markdown files.

Same chunks as the local keyword index (app/knowledge.py): app/sources.json (publishable files only) plus the
operator's Git-ignored app/sources.private.json, the only list allowed to name internal materials.
Each run recreates the index, embeds every chunk with the South India embedding deployment and uploads it.
The index has an Azure OpenAI vectorizer, so queries are vectorized inside AI Search with its managed identity.
Authentication is Microsoft Entra ID only (az login): Search Index Data Contributor, Search Service Contributor
and Cognitive Services OpenAI User.

Usage: python build_index.py --search-endpoint URL --embedding-endpoint URL [--index NAME] [--deployment NAME]
"""

from __future__ import annotations

import argparse
import hashlib
import sys
from pathlib import Path

from azure.identity import DefaultAzureCredential, get_bearer_token_provider
from azure.search.documents import SearchClient
from azure.search.documents.indexes import SearchIndexClient
from azure.search.documents.indexes.models import (
    AzureOpenAIVectorizer,
    AzureOpenAIVectorizerParameters,
    HnswAlgorithmConfiguration,
    SearchableField,
    SearchField,
    SearchFieldDataType,
    SearchIndex,
    SemanticConfiguration,
    SemanticField,
    SemanticPrioritizedFields,
    SemanticSearch,
    SimpleField,
    VectorSearch,
    VectorSearchProfile,
)
from openai import AzureOpenAI

AVATAR_DIR = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(AVATAR_DIR / "app"))

from knowledge import Chunk, load_chunks  # noqa: E402

REPO_ROOT = AVATAR_DIR.parents[1]
EMBEDDING_MODEL = "text-embedding-3-large"
DIMENSIONS = 3072
ANALYZER = "ja.microsoft"  # Japanese and English text; keeps Japanese words together
EMBED_BATCH = 16
UPLOAD_BATCH = 100


def doc_id(chunk: Chunk, position: int) -> str:
    return hashlib.sha1(f"{chunk.source}#{position}".encode()).hexdigest()


def build_index(name: str, embedding_endpoint: str, deployment: str) -> SearchIndex:
    return SearchIndex(
        name=name,
        fields=[
            SimpleField(name="id", type=SearchFieldDataType.String, key=True),
            SimpleField(name="source", type=SearchFieldDataType.String, filterable=True, facetable=True),
            SearchableField(name="section", type=SearchFieldDataType.String, analyzer_name=ANALYZER),
            SearchableField(name="content", type=SearchFieldDataType.String, analyzer_name=ANALYZER),
            SearchField(
                name="contentVector",
                type=SearchFieldDataType.Collection(SearchFieldDataType.Single),
                searchable=True,
                vector_search_dimensions=DIMENSIONS,
                vector_search_profile_name="default",
            ),
        ],
        vector_search=VectorSearch(
            algorithms=[HnswAlgorithmConfiguration(name="hnsw")],
            vectorizers=[
                AzureOpenAIVectorizer(
                    vectorizer_name="aoai",
                    parameters=AzureOpenAIVectorizerParameters(
                        resource_url=embedding_endpoint,
                        deployment_name=deployment,
                        model_name=EMBEDDING_MODEL,
                    ),
                )
            ],
            profiles=[VectorSearchProfile(name="default", algorithm_configuration_name="hnsw", vectorizer_name="aoai")],
        ),
        semantic_search=SemanticSearch(
            configurations=[
                SemanticConfiguration(
                    name="default",
                    prioritized_fields=SemanticPrioritizedFields(
                        title_field=SemanticField(field_name="section"),
                        content_fields=[SemanticField(field_name="content")],
                    ),
                )
            ]
        ),
    )


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--search-endpoint", required=True)
    parser.add_argument("--embedding-endpoint", required=True)
    parser.add_argument("--index", default="avatar-qa-docs")
    parser.add_argument("--deployment", default="text-embedding-3-large")
    args = parser.parse_args()

    credential = DefaultAzureCredential(exclude_interactive_browser_credential=True)
    chunks = load_chunks(REPO_ROOT, AVATAR_DIR / "app")
    print(f"{len(chunks)} chunks from {len({c.source for c in chunks})} files")

    aoai = AzureOpenAI(
        azure_endpoint=args.embedding_endpoint,
        api_version="2024-10-21",
        azure_ad_token_provider=get_bearer_token_provider(credential, "https://cognitiveservices.azure.com/.default"),
        max_retries=8,
    )
    vectors: list[list[float]] = []
    for start in range(0, len(chunks), EMBED_BATCH):
        batch = chunks[start : start + EMBED_BATCH]
        response = aoai.embeddings.create(model=args.deployment, input=[f"{c.heading}\n{c.text}" for c in batch])
        vectors.extend(item.embedding for item in response.data)
        print(f"embedded {len(vectors)}/{len(chunks)}", end="\r")
    print()

    index_client = SearchIndexClient(args.search_endpoint, credential)
    if args.index in set(index_client.list_index_names()):
        index_client.delete_index(args.index)
    index_client.create_index(build_index(args.index, args.embedding_endpoint.rstrip("/"), args.deployment))
    print(f"created index {args.index}")

    positions: dict[str, int] = {}
    documents = []
    for chunk, vector in zip(chunks, vectors):
        position = positions.get(chunk.source, 0)
        positions[chunk.source] = position + 1
        documents.append({
            "id": doc_id(chunk, position),
            "source": chunk.source,
            "section": chunk.heading,
            "content": chunk.text,
            "contentVector": vector,
        })
    search_client = SearchClient(args.search_endpoint, args.index, credential)
    failed = 0
    for start in range(0, len(documents), UPLOAD_BATCH):
        results = search_client.upload_documents(documents[start : start + UPLOAD_BATCH])
        failed += sum(1 for r in results if not r.succeeded)
    print(f"uploaded {len(documents) - failed}/{len(documents)} documents")
    if failed:
        raise SystemExit(f"{failed} documents failed to upload")


if __name__ == "__main__":
    main()
