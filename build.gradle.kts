/*
 * Copyright 2026 Davils
 *
 * Licensed under the Apache License, Version 2.0 (the "License");
 * you may not use this file except in compliance with the License.
 * You may obtain a copy of the License at
 *
 *     http://www.apache.org/licenses/LICENSE-2.0
 *
 * Unless required by applicable law or agreed to in writing, software
 * distributed under the License is distributed on an "AS IS" BASIS,
 * WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
 * See the License for the specific language governing permissions and
 * limitations under the License.
 */

// The Davils libraries and the direct edges between them. kreateLocalPublishAll publishes them
// locally in this order; a cycle or an edge to an undeclared library fails while configuring.
// Every name is the root project name of the repository, and every repository is a sibling of
// this one. kortex and kiro are leaves: they are built locally and never take part in a release.

plugins {
    id("com.davils.kreate") version "5.7.0"
}

kreate {
    local {
        workspace {
            root = file("..")

            library("kore") { path = "kore" }
            library("kaml") { path = "kaml"; dependsOn("kore") }
            library("kxml") { path = "kxml"; dependsOn("kore") }
            library("konfetti") { path = "konfetti"; dependsOn("kore") }
            library("kollect") { path = "kollect"; dependsOn("kore", "konfetti") }
            library("knot") { path = "knot"; dependsOn("kore", "konfetti", "kollect") }
            library("kontinuity") { path = "kontinuity"; dependsOn("kore", "konfetti", "kollect") }
            library("konnect") { path = "konnect"; dependsOn("kore", "konfetti", "kollect", "knot", "kontinuity") }
            library("krypt") { path = "krypt"; dependsOn("kore", "konfetti", "kollect", "kontinuity", "konnect") }
            library("katalog") { path = "katalog"; dependsOn("kore", "konfetti", "kollect", "knot", "kontinuity") }
            library("konfig") { path = "konfig"; dependsOn("kore", "konfetti", "kollect", "knot", "katalog", "kaml") }
            library("kheck") {
                path = "kheck"
                dependsOn("kore", "konfetti", "kollect", "knot", "kontinuity", "krypt", "katalog", "konfig")
            }
            library("kron") { path = "kron"; dependsOn("kore", "konfetti", "kollect", "knot", "kontinuity", "kaml", "kheck") }
            library("kontext") {
                path = "kontext"
                dependsOn("kore", "konfetti", "kollect", "knot", "kontinuity", "konnect", "krypt", "kaml", "kheck")
            }
            library("kapi") {
                path = "kapi"
                dependsOn("kore", "konfetti", "kollect", "kontinuity", "konnect", "krypt", "kaml", "kxml")
            }
            library("kostgres") {
                path = "kostgres"
                dependsOn("kore", "konfetti", "kollect", "knot", "kontinuity", "konnect", "krypt", "kheck")
            }
            library("kredis") {
                path = "kredis"
                dependsOn("kore", "konfetti", "kollect", "knot", "kontinuity", "konnect", "krypt", "kheck")
            }
            library("kvant") { path = "kvant"; dependsOn("kore", "konfetti", "kollect", "knot", "kontinuity", "konnect", "krypt") }
            library("kourier") {
                path = "kourier"
                dependsOn("kore", "konfetti", "kollect", "knot", "kontinuity", "konnect", "krypt", "kheck")
            }
            library("kiro") { path = "kiro"; dependsOn("kore", "knot") }
            library("kortex") {
                path = "kortex"
                dependsOn(
                    "kore", "konfetti", "kollect", "knot", "kontinuity", "konnect", "krypt", "katalog", "konfig",
                    "kheck", "kron", "kontext", "kapi", "kostgres", "kredis", "kvant",
                )
            }
        }
    }
}

// The graph above as JSON, for the release train (scripts/release-train.sh). It is the only place
// the edges live; the script never keeps a copy.
val workspaceGraph = tasks.register("workspaceGraph") {
    group = "kreate local"
    description = "Writes the libraries of the workspace and their edges to build/workspace-graph.json."

    val libraries = kreate.local.workspace.libraries
    val entries = provider {
        libraries.sortedBy { it.name }.map { library ->
            Triple(library.name, library.path.get(), library.dependencies.get().sorted())
        }
    }
    val output = layout.buildDirectory.file("workspace-graph.json")
    inputs.property("entries", entries.map { it.toString() })
    outputs.file(output)

    doLast {
        val json = entries.get().joinToString(",\n", "[\n", "\n]\n") { (name, path, dependencies) ->
            val edges = dependencies.joinToString(", ") { "\"$it\"" }
            "  {\"name\": \"$name\", \"path\": \"$path\", \"dependsOn\": [$edges]}"
        }
        output.get().asFile.writeText(json)
    }
}
