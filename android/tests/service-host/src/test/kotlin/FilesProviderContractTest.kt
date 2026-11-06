package host

import android.content.Context
import android.database.Cursor
import android.os.ParcelFileDescriptor
import android.provider.DocumentsContract.Document
import android.provider.DocumentsContract.Root
import com.follow.clash.service.FilesProvider
import java.io.File
import java.io.FileNotFoundException
import java.nio.file.Files
import org.junit.After
import org.junit.Assert.*
import org.junit.Before
import org.junit.Test

class FilesProviderContractTest {
    private lateinit var workspace: File
    private lateinit var root: File
    private lateinit var provider: FilesProvider

    @Before
    fun setup() {
        workspace = Files.createTempDirectory("files-provider-contract-").toFile()
        root = File(workspace, "files").apply { mkdir() }
        provider = FilesProvider().apply { context = Context(root) }
        ParcelFileDescriptor.documentOpens.clear()
    }

    @After
    fun cleanup() {
        workspace.deleteRecursively()
        ParcelFileDescriptor.documentOpens.clear()
    }

    private fun Cursor.string(column: String): String? =
        getString(getColumnIndexOrThrow(column))

    private fun Cursor.integer(column: String): Int =
        getInt(getColumnIndexOrThrow(column))

    private fun assertRejected(documentId: String) {
        assertThrows(FileNotFoundException::class.java) {
            provider.queryDocument(documentId, null)
        }
        assertThrows(FileNotFoundException::class.java) {
            provider.queryChildDocuments(documentId, null, null)
        }
        assertThrows(FileNotFoundException::class.java) {
            provider.openDocument(documentId, "r", null)
        }
        assertTrue(ParcelFileDescriptor.documentOpens.isEmpty())
    }

    @Test
    fun rootMetadataMatchesTheDecodedApk() {
        assertTrue(provider.onCreate())
        provider.queryRoots(null).use { cursor ->
            assertEquals(1, cursor.count)
            assertTrue(cursor.moveToFirst())
            assertEquals("0", cursor.string(Root.COLUMN_ROOT_ID))
            assertEquals("/", cursor.string(Root.COLUMN_DOCUMENT_ID))
            assertEquals("Dick Service", cursor.string(Root.COLUMN_TITLE))
            assertEquals("Data", cursor.string(Root.COLUMN_SUMMARY))
            assertEquals(Root.FLAG_LOCAL_ONLY, cursor.integer(Root.COLUMN_FLAGS))
        }
    }

    @Test
    fun rootMetadataHonorsCustomProjection() {
        val projection = arrayOf(Root.COLUMN_SUMMARY, Root.COLUMN_DOCUMENT_ID)
        provider.queryRoots(projection).use { cursor ->
            assertArrayEquals(projection, cursor.columnNames)
            assertTrue(cursor.moveToFirst())
            assertEquals("Data", cursor.getString(0))
            assertEquals("/", cursor.getString(1))
        }
    }

    @Test
    fun rootDocumentUsesTheAppDirectoryRatherThanFilesystemRoot() {
        provider.queryDocument("/", null).use { cursor ->
            assertTrue(cursor.moveToFirst())
            assertEquals(root.canonicalPath, cursor.string(Document.COLUMN_DOCUMENT_ID))
            assertEquals(Document.MIME_TYPE_DIR, cursor.string(Document.COLUMN_MIME_TYPE))
            assertEquals(0, cursor.integer(Document.COLUMN_FLAGS))
        }
    }

    @Test
    fun rootChildrenStayInsideTheAppDirectory() {
        val child = File(root, "config.yaml").apply { writeText("rules: []") }
        File(workspace, "outside.yaml").writeText("outside")
        provider.queryChildDocuments("/", null, null).use { cursor ->
            assertEquals(1, cursor.count)
            assertTrue(cursor.moveToFirst())
            assertEquals(child.canonicalPath, cursor.string(Document.COLUMN_DOCUMENT_ID))
            assertEquals(Document.FLAG_SUPPORTS_WRITE, cursor.integer(Document.COLUMN_FLAGS))
        }
    }

    @Test
    fun directoriesDoNotAdvertiseUnsupportedWriteOrDelete() {
        val directory = File(root, "profiles").apply { mkdir() }
        provider.queryDocument(directory.path, null).use { cursor ->
            assertTrue(cursor.moveToFirst())
            assertEquals(0, cursor.integer(Document.COLUMN_FLAGS))
            assertEquals(Document.MIME_TYPE_DIR, cursor.string(Document.COLUMN_MIME_TYPE))
        }
    }

    @Test
    fun rejectsAbsolutePathsOutsideTheAppDirectory() {
        assertRejected(File(workspace, "outside.yaml").apply { writeText("outside") }.path)
    }

    @Test
    fun rejectsSiblingPathsThatOnlyShareTheRootPrefix() {
        val sibling = File(workspace, "files-other").apply { mkdir() }
        assertRejected(File(sibling, "config.yaml").apply { writeText("outside") }.path)
    }

    @Test
    fun rejectsParentTraversal() {
        File(workspace, "outside.yaml").writeText("outside")
        assertRejected(File(root, "../outside.yaml").path)
    }

    @Test
    fun rejectsSymlinksPointingOutsideTheAppDirectory() {
        val outside = File(workspace, "outside.yaml").apply { writeText("outside") }
        val link = Files.createSymbolicLink(File(root, "link.yaml").toPath(), outside.toPath())
        assertRejected(link.toString())
    }

    @Test
    fun permitsCanonicalPathsWithinTheAppDirectory() {
        File(root, "profiles").mkdir()
        val child = File(root, "config.yaml").apply { writeText("rules: []") }
        val path = File(root, "profiles/../config.yaml").path
        provider.queryDocument(path, null).use { cursor ->
            assertTrue(cursor.moveToFirst())
            assertEquals(child.canonicalPath, cursor.string(Document.COLUMN_DOCUMENT_ID))
            assertEquals(Document.FLAG_SUPPORTS_WRITE, cursor.integer(Document.COLUMN_FLAGS))
        }
        provider.openDocument(path, "r", null).use {}
        assertEquals(listOf(child.canonicalFile to 0x10000000), ParcelFileDescriptor.documentOpens)
    }

    @Test
    fun missingContextRejectsDocumentAccess() {
        provider.context = null
        assertRejected("/")
    }
}
