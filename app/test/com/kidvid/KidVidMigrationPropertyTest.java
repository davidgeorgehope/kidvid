package com.kidvid;

import org.junit.After;
import org.junit.Before;
import org.junit.Test;

import java.io.File;
import java.io.FileOutputStream;
import java.io.IOException;
import java.nio.file.Files;
import java.nio.file.Paths;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.List;
import java.util.Random;

import static org.junit.Assert.assertArrayEquals;
import static org.junit.Assert.assertEquals;
import static org.junit.Assert.assertFalse;
import static org.junit.Assert.assertTrue;

/**
 * Seeded property checks for {@link VideoMigration}. The examples in
 * {@link KidVidMigrationTest} cover the known /sdcard alias bug; these
 * generate more path spellings, symlink chains, sizes, and hard links.
 *
 * <p>Safety property: a path that is the same file as the source (including
 * through a symlink the way {@code /sdcard} aliases {@code /storage/emulated/0})
 * is never classified as a duplicate, so the migrate loop must not delete it.
 * Distinct regular files of equal length may be deleted, and doing so leaves
 * the destination bytes unchanged. Hard links are different directory entries,
 * so removing one name leaves the other.
 */
public class KidVidMigrationPropertyTest {

    private static final long SEED = 20261212L;
    private static final int TRIALS = 40;

    private File tmpRoot;

    @Before
    public void setUp() throws IOException {
        tmpRoot = Files.createTempDirectory("kidvid-mig-prop-").toFile();
    }

    @After
    public void tearDown() {
        deleteRecursively(tmpRoot);
    }

    @Test
    public void pathAliasesOfOneFileAreNeverDuplicates() throws IOException {
        Random random = new Random(SEED);
        for (int trial = 0; trial < TRIALS; trial++) {
            String where = at("aliases", trial);
            File trialDir = new File(tmpRoot, "alias-" + trial);
            assertTrue(trialDir.mkdirs());
            byte[] data = randomPayload(random);
            String name = randomFileName(random);

            File realDir = new File(trialDir, "storage/emulated/0/videos");
            assertTrue(realDir.mkdirs());
            File real = writeFile(new File(realDir, name), data);

            File sdcard = new File(trialDir, "sdcard");
            Files.createSymbolicLink(sdcard.toPath(), new File(trialDir, "storage/emulated/0").toPath());
            File viaSdcard = new File(sdcard, "videos/" + name);

            File linkDir = new File(trialDir, "links");
            assertTrue(linkDir.mkdirs());
            File relativeLink = new File(linkDir, name);
            Files.createSymbolicLink(
                    relativeLink.toPath(),
                    Paths.get("..", "storage", "emulated", "0", "videos", name));

            File absoluteLink = new File(trialDir, "absolute-" + trial + ".mp4");
            Files.createSymbolicLink(absoluteLink.toPath(), real.toPath());

            File midLink = new File(trialDir, "mid-" + trial + ".mp4");
            Files.createSymbolicLink(midLink.toPath(), absoluteLink.toPath());
            File outerLink = new File(trialDir, "outer-" + trial + ".mp4");
            Files.createSymbolicLink(outerLink.toPath(), midLink.toPath());

            File dotLink = new File(trialDir, "dot-" + trial + ".mp4");
            Files.createSymbolicLink(
                    dotLink.toPath(),
                    Paths.get(realDir.getAbsolutePath(), ".", name));

            List<File> aliases = new ArrayList<File>();
            aliases.add(real);
            aliases.add(new File(real.getAbsolutePath()));
            aliases.add(new File(realDir, "./" + name));
            aliases.add(new File(realDir.getAbsolutePath() + "/./" + name));
            aliases.add(new File(realDir, "missing/../" + name));
            aliases.add(viaSdcard);
            aliases.add(relativeLink);
            aliases.add(absoluteLink);
            aliases.add(midLink);
            aliases.add(outerLink);
            aliases.add(dotLink);

            for (int i = 0; i < aliases.size(); i++) {
                assertNotDuplicateAlias(real, aliases.get(i), data, where + " alias " + i);
                for (int j = i + 1; j < aliases.size(); j++) {
                    assertTrue(where + " alias " + i + " vs " + j,
                            VideoMigration.isSameFile(aliases.get(i), aliases.get(j)));
                    assertFalse(where + " delete alias " + i + " vs " + j,
                            VideoMigration.shouldDeleteSourceAsDuplicate(aliases.get(i), aliases.get(j)));
                }
            }

            assertTrue(where + " directory alias",
                    VideoMigration.isSameFile(new File(trialDir, "storage/emulated/0"), sdcard));
            assertFalse(where + " directory is not a file duplicate",
                    VideoMigration.shouldDeleteSourceAsDuplicate(
                            new File(trialDir, "storage/emulated/0"), sdcard));
            assertArrayEquals(where + " bytes intact", data, Files.readAllBytes(real.toPath()));
        }
    }

    @Test
    public void distinctEqualLengthFilesAreDuplicatesAndDestSurvives() throws IOException {
        Random random = new Random(SEED);
        for (int trial = 0; trial < TRIALS; trial++) {
            String where = at("equal-length", trial);
            File trialDir = new File(tmpRoot, "dup-" + trial);
            File srcDir = new File(trialDir, "sdcard/videos");
            File destDir = new File(trialDir, "expand/videos");
            assertTrue(srcDir.mkdirs());
            assertTrue(destDir.mkdirs());
            byte[] data = randomPayload(random);
            String name = randomFileName(random);

            File source = writeFile(new File(srcDir, name), data);
            byte[] twin = Arrays.copyOf(data, data.length);
            if (twin.length > 0) {
                twin[twin.length - 1] ^= 0x5a;
            }
            File dest = writeFile(new File(destDir, name), twin);
            assertFalse(where, VideoMigration.isSameFile(source, dest));
            assertTrue(where + " same length is a duplicate even when bytes differ",
                    VideoMigration.shouldDeleteSourceAsDuplicate(source, dest));
            assertTrue(where + " symmetric",
                    VideoMigration.shouldDeleteSourceAsDuplicate(dest, source));
            byte[] kept = Files.readAllBytes(dest.toPath());
            assertTrue(where + " delete source", source.delete());
            assertFalse(where + " source gone", source.exists());
            assertTrue(where + " dest remains", dest.exists());
            assertArrayEquals(where + " dest bytes", kept, Files.readAllBytes(dest.toPath()));

            File hardSource = writeFile(new File(srcDir, "hard-" + name), data);
            File hardDest = new File(destDir, "hard-" + name);
            Files.createLink(hardDest.toPath(), hardSource.toPath());
            assertFalse(where + " hard link is a different path",
                    VideoMigration.isSameFile(hardSource, hardDest));
            assertTrue(where + " hard link same inode",
                    Files.isSameFile(hardSource.toPath(), hardDest.toPath()));
            assertTrue(where + " hard link name may be removed",
                    VideoMigration.shouldDeleteSourceAsDuplicate(hardSource, hardDest));
            byte[] hardKept = Files.readAllBytes(hardDest.toPath());
            assertTrue(hardSource.delete());
            assertFalse(hardSource.exists());
            assertArrayEquals(where + " hard link dest", hardKept, Files.readAllBytes(hardDest.toPath()));
        }
    }

    @Test
    public void mismatchedMissingAndNonFilesAreNotDuplicates() throws IOException {
        Random random = new Random(SEED);
        for (int trial = 0; trial < TRIALS; trial++) {
            String where = at("mismatch", trial);
            File trialDir = new File(tmpRoot, "miss-" + trial);
            assertTrue(trialDir.mkdirs());
            byte[] data = randomPayload(random);
            File source = writeFile(new File(trialDir, randomFileName(random)), data);

            byte[] other = new byte[data.length + 1 + random.nextInt(8)];
            random.nextBytes(other);
            File longer = writeFile(new File(trialDir, "longer-" + trial + ".mp4"), other);
            assertFalse(where + " longer",
                    VideoMigration.shouldDeleteSourceAsDuplicate(source, longer));
            assertFalse(where + " longer reverse",
                    VideoMigration.shouldDeleteSourceAsDuplicate(longer, source));
            assertTrue(source.exists());
            assertTrue(longer.exists());

            if (data.length > 0) {
                File shorter = writeFile(
                        new File(trialDir, "shorter-" + trial + ".mp4"),
                        Arrays.copyOf(data, data.length - 1));
                assertFalse(where + " shorter",
                        VideoMigration.shouldDeleteSourceAsDuplicate(source, shorter));
            }

            File missing = new File(trialDir, "missing-" + trial + ".mp4");
            assertFalse(missing.exists());
            assertFalse(where + " missing dest",
                    VideoMigration.shouldDeleteSourceAsDuplicate(source, missing));
            assertFalse(where + " missing source",
                    VideoMigration.shouldDeleteSourceAsDuplicate(missing, source));
            assertFalse(where + " both missing",
                    VideoMigration.shouldDeleteSourceAsDuplicate(missing, new File(trialDir, "also-missing.mp4")));
            assertFalse(where + " directory vs file",
                    VideoMigration.shouldDeleteSourceAsDuplicate(trialDir, source));
            assertFalse(where + " file vs directory",
                    VideoMigration.shouldDeleteSourceAsDuplicate(source, trialDir));
            assertTrue(where + " source survived", source.exists());
            assertArrayEquals(data, Files.readAllBytes(source.toPath()));
        }
    }

    @Test
    public void nullArgumentsAreNotSameAndNotDuplicates() {
        assertFalse(VideoMigration.isSameFile(null, null));
        assertFalse(VideoMigration.shouldDeleteSourceAsDuplicate(null, null));
        Random random = new Random(SEED);
        for (int trial = 0; trial < TRIALS; trial++) {
            File file = new File(tmpRoot, "null-" + trial + "-" + randomFileName(random));
            String where = at("null", trial);
            assertFalse(where, VideoMigration.isSameFile(null, file));
            assertFalse(where, VideoMigration.isSameFile(file, null));
            assertFalse(where, VideoMigration.shouldDeleteSourceAsDuplicate(null, file));
            assertFalse(where, VideoMigration.shouldDeleteSourceAsDuplicate(file, null));
            assertContract(null, file, where);
            assertContract(file, null, where);
            assertContract(null, null, where);
        }
    }

    @Test
    public void duplicateDecisionIsSymmetricAndStable() throws IOException {
        Random random = new Random(SEED);
        for (int trial = 0; trial < TRIALS; trial++) {
            String where = at("contract", trial);
            File trialDir = new File(tmpRoot, "contract-" + trial);
            assertTrue(trialDir.mkdirs());
            List<File> files = new ArrayList<File>();
            int count = 3 + random.nextInt(4);
            for (int i = 0; i < count; i++) {
                files.add(writeFile(new File(trialDir, "f" + i + "-" + randomFileName(random)), randomPayload(random)));
            }
            File linked = new File(trialDir, "link-" + trial + ".mp4");
            Files.createSymbolicLink(linked.toPath(), files.get(0).toPath());
            files.add(linked);
            files.add(new File(trialDir, "absent-" + trial + ".mp4"));
            files.add(trialDir);
            for (int i = 0; i < files.size(); i++) {
                for (int j = 0; j < files.size(); j++) {
                    assertContract(files.get(i), files.get(j), where + " pair " + i + "," + j);
                }
            }
        }
    }

    @Test
    public void symlinkCyclesDoNotDeleteEitherPath() throws IOException {
        Random random = new Random(SEED);
        for (int trial = 0; trial < TRIALS; trial++) {
            String where = at("cycle", trial);
            File trialDir = new File(tmpRoot, "cycle-" + trial);
            assertTrue(trialDir.mkdirs());
            String leftName = "a-" + random.nextInt(1000);
            String rightName = "b-" + random.nextInt(1000);
            File left = new File(trialDir, leftName);
            File right = new File(trialDir, rightName);
            Files.createSymbolicLink(left.toPath(), right.toPath());
            Files.createSymbolicLink(right.toPath(), left.toPath());
            assertFalse(where, VideoMigration.shouldDeleteSourceAsDuplicate(left, right));
            assertFalse(where, VideoMigration.shouldDeleteSourceAsDuplicate(right, left));
            assertTrue(where + " reflexive path", VideoMigration.isSameFile(left, left));
            assertFalse(where + " reflexive delete",
                    VideoMigration.shouldDeleteSourceAsDuplicate(left, left));

            File self = new File(trialDir, "self-" + trial);
            Files.createSymbolicLink(self.toPath(), Paths.get(self.getName()));
            assertFalse(where + " self loop",
                    VideoMigration.shouldDeleteSourceAsDuplicate(self, self));
            assertTrue(where + " cycle links remain", Files.isSymbolicLink(left.toPath()));
            assertTrue(where + " cycle links remain", Files.isSymbolicLink(right.toPath()));
            assertTrue(where + " self link remains", Files.isSymbolicLink(self.toPath()));
        }
    }

    private static void assertNotDuplicateAlias(File real, File alias, byte[] data, String where)
            throws IOException {
        assertTrue(where + " same file", VideoMigration.isSameFile(real, alias));
        assertTrue(where + " same file reverse", VideoMigration.isSameFile(alias, real));
        assertFalse(where + " must not delete real",
                VideoMigration.shouldDeleteSourceAsDuplicate(real, alias));
        assertFalse(where + " must not delete alias",
                VideoMigration.shouldDeleteSourceAsDuplicate(alias, real));
        // Same check the migrate loop uses: only delete when classified as a duplicate.
        if (VideoMigration.shouldDeleteSourceAsDuplicate(real, alias)) {
            real.delete();
        }
        assertTrue(where + " real survived", real.exists());
        assertArrayEquals(where + " bytes", data, Files.readAllBytes(real.toPath()));
    }

    private static void assertContract(File source, File dest, String where) {
        boolean same = VideoMigration.isSameFile(source, dest);
        assertEquals(where + " same-file symmetric", same, VideoMigration.isSameFile(dest, source));
        boolean delete = VideoMigration.shouldDeleteSourceAsDuplicate(source, dest);
        assertEquals(where + " stable",
                delete, VideoMigration.shouldDeleteSourceAsDuplicate(source, dest));
        assertEquals(where + " delete symmetric",
                delete, VideoMigration.shouldDeleteSourceAsDuplicate(dest, source));
        if (same) {
            assertFalse(where + " same file is not a duplicate", delete);
        }
        boolean bothFiles = source != null && dest != null && source.isFile() && dest.isFile();
        boolean equalLength = bothFiles && source.length() == dest.length();
        if (!bothFiles || !equalLength || same) {
            assertFalse(where + " unsafe delete", delete);
        } else {
            assertTrue(where + " equal-length distinct files are duplicates", delete);
        }
    }

    private static String at(String name, int trial) {
        return name + " seed=" + SEED + " trial=" + trial;
    }

    private static String randomFileName(Random random) {
        String alphabet = "abcdef0123456789";
        int length = 1 + random.nextInt(10);
        StringBuilder name = new StringBuilder();
        for (int i = 0; i < length; i++) {
            name.append(alphabet.charAt(random.nextInt(alphabet.length())));
        }
        if (random.nextInt(4) == 0) {
            name.append(" clip");
        }
        name.append(".mp4");
        return name.toString();
    }

    private static byte[] randomPayload(Random random) {
        byte[] data = new byte[random.nextInt(48)];
        random.nextBytes(data);
        return data;
    }

    private static File writeFile(File file, byte[] contents) throws IOException {
        File parent = file.getParentFile();
        if (parent != null && !parent.exists()) {
            assertTrue(parent.mkdirs());
        }
        try (FileOutputStream out = new FileOutputStream(file)) {
            out.write(contents);
        }
        return file;
    }

    private static void deleteRecursively(File file) {
        if (file == null) {
            return;
        }
        if (Files.isSymbolicLink(file.toPath())) {
            file.delete();
            return;
        }
        if (!file.exists()) {
            return;
        }
        File[] kids = file.listFiles();
        if (kids != null) {
            for (File kid : kids) {
                deleteRecursively(kid);
            }
        }
        file.delete();
    }
}
